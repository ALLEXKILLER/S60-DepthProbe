import Foundation
import AVFoundation
import UIKit
import Combine
import ARKit
import simd
import CoreImage
import Vision

// Depth and calibration stay in the sensor's unmirrored coordinate system.
struct Calibration: Encodable {
    let fx, fy, cx, cy, rw, rh, lx, ly: Float
    let lut: [Float]
    init(_ camera: AVCameraCalibrationData) {
        let k = camera.intrinsicMatrix
        fx = k.columns.0.x
        fy = k.columns.1.y
        cx = k.columns.2.x
        cy = k.columns.2.y
        let size = camera.intrinsicMatrixReferenceDimensions
        rw = Float(size.width)
        rh = Float(size.height)
        lx = Float(camera.lensDistortionCenter.x)
        ly = Float(camera.lensDistortionCenter.y)
        let data = camera.lensDistortionLookupTable ?? Data()
        var values = [Float](repeating: 0, count: data.count / 4)
        _ = values.withUnsafeMutableBytes { data.copyBytes(to: $0) }
        lut = values
    }
}

final class DepthEngine: NSObject, ObservableObject, AVCaptureDataOutputSynchronizerDelegate {
    @Published private(set) var streaming = false
    @Published private(set) var link = "传输已关闭"
    private lazy var cable = Cable(queue: queue) { [weak self] message, active in
        DispatchQueue.main.async {
            self?.streaming = active
            self?.link = message
        }
    }
    private let color = AVCaptureVideoDataOutput()
    private var sync: AVCaptureDataOutputSynchronizer?
    func transmit(_ enable: Bool, peer: Peer? = nil) {
        queue.async {
            if enable && self.active {
                if self.frontAR {
                    self.origin = AreaOrigin(center:.zero,fromWorld:simd_float3x3(diagonal:SIMD3<Float>(1,-1,-1)),
                                             lock:UInt32.random(in:1...UInt32.max))
                }
                self.cable.start(peer)
            } else {
                self.origin = nil
                self.cable.stop()
            }
        }
    }
    @Published private(set) var status = "正在检查相机权限"
    @Published private(set) var preview: UIImage?
    @Published private(set) var range = "等待深度"
    @Published private(set) var ready = false
    @Published private(set) var check: DepthCheck?
    private var stabilizer = StableDepth()
    private var stabilize = true
    private let renderer = CIContext()
    private let queue = DispatchQueue(label: "s60.capture", qos: .userInitiated)
    private let session = AVCaptureSession()
    private let stream = AVCaptureDepthDataOutput()
    private var configured = false
    private var active = false
    private var frontAR = false
    private var room: ARSession?
    private var origin: AreaOrigin?
    private var lastPreview = -Double.infinity
    private var lastArrival = 0.0
    @Published private(set) var scanText = ""
    private var scanRequest: VNDetectBarcodesRequest?
    private var nextScan = 0.0

    func scanCodes(_ enabled: Bool) {
        scanText = ""
        queue.async {
            self.scanRequest = enabled ? VNDetectBarcodesRequest() : nil
            self.scanRequest?.symbologies = [.qr]
            self.nextScan = 0
        }
    }

    // Reuse the synchronized, unmirrored front video. Never start a competing capture session.
    private func readCode(_ buffer: CVPixelBuffer, at now: Double) {
        guard let request = scanRequest, now >= nextScan else { return }
        nextScan = now + 0.22
        let handler = VNImageRequestHandler(cvPixelBuffer:buffer,options:[:])
        guard (try? handler.perform([request])) != nil, let codes = request.results else { return }
        let values = codes.compactMap { $0.payloadStringValue }
        guard let text = values.first(where: { $0.hasPrefix("PH1/H/") }) ?? values.first else { return }
        DispatchQueue.main.async { self.scanText = text }
    }

    func run(front: Bool, steady: Bool) {
        queue.async {
            if self.active && self.stabilize == steady && self.frontAR == front {return}
            self.active = true
            self.stabilize = steady
            self.stabilizer = StableDepth()
            self.frontAR = front
            self.room?.pause()
            self.room?.delegate = nil
            self.room = nil
            self.origin = nil
            if self.session.isRunning {self.session.stopRunning()}
            DispatchQueue.main.async {
                self.preview = nil
                self.ready = false
                self.range = "等待深度"
                self.check = nil
                self.status = "正在切换相机"
            }
            switch AVCaptureDevice.authorizationStatus(for: .video) {
            case .authorized:
                self.startSession()
            case .notDetermined:
                AVCaptureDevice.requestAccess(for: .video) { allowed in
                    self.queue.async {
                        if allowed { self.startSession() }
                        else { self.report("请在系统设置中允许相机访问。", ready: false) }
                    }
                }
            default:
                self.report("请在系统设置中允许相机访问。", ready: false)
            }
        }
    }

    func stop() {
        queue.async {
            self.active = false
            self.room?.pause()
            self.room?.delegate = nil
            self.room = nil
            self.origin = nil
            self.cable.stop()
            if self.session.isRunning { self.session.stopRunning() }
            DispatchQueue.main.async {
                self.preview = nil
                self.range = "等待深度"
                self.check = nil
                self.ready = false
            }
        }
    }

    private func report(_ message: String, ready: Bool) {
        DispatchQueue.main.async {
            self.status = message
            self.ready = ready
        }
    }

    private func startSession() {
        guard active else { return }
        if frontAR {startArea(); return}
        if !configured {
            guard let device = AVCaptureDevice.default(.builtInTrueDepthCamera, for: .video, position: .front) else {
                report("需要带有前置原深感相机的 iPhone 真机。", ready: false)
                return
            }
            do {
                let input = try AVCaptureDeviceInput(device: device)
                let pairs = device.formats.flatMap { video in
                    video.supportedDepthDataFormats.compactMap { depth -> (AVCaptureDevice.Format, AVCaptureDevice.Format)? in
                        let type = CMFormatDescriptionGetMediaSubType(depth.formatDescription)
                        guard type == kCVPixelFormatType_DepthFloat16 || type == kCVPixelFormatType_DepthFloat32 else { return nil }
                        let dz = CMVideoFormatDescriptionGetDimensions(depth.formatDescription)
                        let rgb = CMVideoFormatDescriptionGetDimensions(video.formatDescription)
                        guard dz.width <= 1280, dz.height <= 1280, rgb.width <= 2560, rgb.width * dz.height == rgb.height * dz.width else { return nil }
                        return (video, depth)
                    }
                }
                let selected = pairs.max { lhs, rhs in
                    let a = CMVideoFormatDescriptionGetDimensions(lhs.1.formatDescription)
                    let b = CMVideoFormatDescriptionGetDimensions(rhs.1.formatDescription)
                    if a.width*a.height != b.width*b.height { return a.width*a.height < b.width*b.height }
                    let aw = CMVideoFormatDescriptionGetDimensions(lhs.0.formatDescription).width
                    let bw = CMVideoFormatDescriptionGetDimensions(rhs.0.formatDescription).width
                    return abs(aw - 1280) > abs(bw - 1280)
                }
                guard let (video, depth) = selected else {
                    report("当前设备未提供浮点深度格式。", ready: false)
                    return
                }
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }
                session.beginConfiguration()
                defer { session.commitConfiguration() }
                guard session.canAddInput(input) else {
                    report("无法连接相机输入。", ready: false)
                    return
                }
                session.addInput(input)
                if session.canSetSessionPreset(.inputPriority) { session.sessionPreset = .inputPriority }
                device.activeFormat = video
                device.activeDepthDataFormat = depth
                guard session.canAddOutput(stream) else {
                    session.removeInput(input)
                    report("当前配置不支持深度输出。", ready: false)
                    return
                }
                session.addOutput(stream)
                stream.isFilteringEnabled = false
                stream.alwaysDiscardsLateDepthData = true
                guard let connection = stream.connection(with: .depthData) else {
                    session.removeOutput(stream)
                    session.removeInput(input)
                    report("未建立深度连接。", ready: false)
                    return
                }
                connection.isEnabled = true
                if connection.isVideoMirroringSupported {
                    connection.automaticallyAdjustsVideoMirroring = false
                    connection.isVideoMirrored = false
                }
                if session.canAddOutput(color) {
                    color.alwaysDiscardsLateVideoFrames = true
                    color.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
                    session.addOutput(color)
                    if let link = color.connection(with: .video), link.isVideoMirroringSupported {
                        link.automaticallyAdjustsVideoMirroring = false
                        link.isVideoMirrored = false
                    }
                    let coordinator = AVCaptureDataOutputSynchronizer(dataOutputs: [stream, color])
                    coordinator.setDelegate(self, queue: queue)
                    sync = coordinator
                } else {
                    session.removeOutput(stream)
                    session.removeInput(input)
                    report("当前配置无法同步颜色与深度。", ready:false)
                    return
                }
                configured = true
            } catch {
                report("相机启动失败 · " + error.localizedDescription, ready: false)
                return
            }
        }
        if !session.isRunning {
            lastPreview = -Double.infinity
            lastArrival = 0
            report("等待前置 TrueDepth 输出", ready: false)
            session.startRunning()
            queue.asyncAfter(deadline: .now() + 4) {
                if self.active && !self.frontAR && self.lastArrival == 0 {
                    self.report("没有收到深度帧。检查相机占用，切到后台再返回。", ready: false)
                }
            }
        }
    }

    func dataOutputSynchronizer(_ synchronizer: AVCaptureDataOutputSynchronizer,
                                didOutput collection: AVCaptureSynchronizedDataCollection) {
        guard let depth = collection.synchronizedData(for: stream) as? AVCaptureSynchronizedDepthData,
              !depth.depthDataWasDropped else { return }
        guard active, !frontAR,
              let sample = collection.synchronizedData(for: color) as? AVCaptureSynchronizedSampleBufferData,
              !sample.sampleBufferWasDropped, let video = CMSampleBufferGetImageBuffer(sample.sampleBuffer)
              else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let time = depth.timestamp.seconds.isFinite ? depth.timestamp.seconds : now
        lastArrival = now
        readCode(video, at:now)
        let data = depth.depthData.converting(toDepthDataType:kCVPixelFormatType_DepthFloat32)
        guard let camera = data.cameraCalibrationData ?? depth.depthData.cameraCalibrationData else {
            report("未取得 TrueDepth 标定参数",ready:false)
            return
        }
        let buf = data.depthDataMap
        let w = CVPixelBufferGetWidth(buf), h = CVPixelBufferGetHeight(buf)
        guard CVPixelBufferGetWidth(video)*h == CVPixelBufferGetHeight(video)*w else {
            report("颜色和深度画幅不匹配，请重开相机。",ready:false)
            return
        }
        guard CVPixelBufferLockBaseAddress(buf,.readOnly) == kCVReturnSuccess else { return }
        defer { CVPixelBufferUnlockBaseAddress(buf,.readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buf) else {return}
        let pitch = CVPixelBufferGetBytesPerRow(buf)
        var clean = [Float]()
        if stabilize {
            var current = [Float](repeating:0,count:w*h)
            current.withUnsafeMutableBytes { dst in
                for y in 0..<h {
                    memcpy(dst.baseAddress!.advanced(by:4*y*w),base.advanced(by:y*pitch),4*w)
                }
            }
            clean = stabilizer.update(current,columns:w,at:time)
        }
        if cable.wants(now) {
            let flags:UInt32 = (stabilize || data.isDepthDataFiltered ? 2 : 0) | (data.depthDataAccuracy == .absolute ? 0 : 4)
            clean.withUnsafeBytes { storage in
                cable.send(seconds:time,now:now,width:w,height:h,
                           depth:stabilize ? storage.baseAddress! : UnsafeRawPointer(base),
                           pitch:stabilize ? w*4 : pitch,video:video,cal:Calibration(camera),flags:flags)
            }
        }
        guard now - lastPreview >= 0.15 else { return }
        lastPreview = now
        let source = CIImage(cvPixelBuffer:video)
        let scale = 520 / source.extent.width
        let small = source.transformed(by:CGAffineTransform(scaleX:scale,y:scale))
        let thumb = renderer.createCGImage(small,from:small.extent).map { UIImage(cgImage:$0) }
        var range = [Float]()
        for y in (h/2-6)...(h/2+6) {
            let row = base.advanced(by:y*pitch).assumingMemoryBound(to:Float.self)
            for x in (w/2-6)...(w/2+6) where row[x] >= 0.08 && row[x] <= 0.85 { range.append(row[x]) }
        }
        range.sort()
        let health = DepthCheck(valid:range.count, total:169,
                                mm:range.count < 10 ? 0 : Int((range[range.count/2] * 1000).rounded()))
        let text = range.count < 10 ? "中心无深度" : String(format:"%.0f mm",range[range.count/2]*1000)
        let kind = data.depthDataAccuracy == .absolute ? "绝对深度" : "相对深度"
        DispatchQueue.main.async {
            self.preview = thumb
            self.check = health
            self.range = "\(text)   ·   \(kind)"
            self.ready = true
            self.status = "屏幕朝向物体，电脑选「定位纸」。让画面露出两边的黑码。"
        }
    }

    private static func thumbnail(_ pixels: [UInt8], width: Int, height: Int) -> UIImage? {
        guard let data = CGDataProvider(data: Data(pixels) as CFData),
              let cg = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                               bytesPerRow: 4*width, space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                               provider: data, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

private struct AreaOrigin {
    let center: SIMD3<Float>
    let fromWorld: simd_float3x3
    let lock: UInt32
}

extension DepthEngine: ARSessionDelegate {
    private func startArea(){
        guard ARFaceTrackingConfiguration.isSupported, ARFaceTrackingConfiguration.supportsWorldTracking else {
            report("未提供前置同步定位，可切换定位纸。",ready:false)
            return
        }
        let config = ARFaceTrackingConfiguration()
        config.isWorldTrackingEnabled = true
        config.worldAlignment = .gravity
        let ar = ARSession()
        ar.delegateQueue = queue
        ar.delegate = self
        room = ar
        lastPreview = -.infinity
        report("前置对准物体，同时让背面相机看到静止环境。", ready:false)
        ar.run(config, options:[.resetTracking,.removeExistingAnchors])
        queue.asyncAfter(deadline:.now()+5) { [weak self, weak ar] in
            guard let self, let ar, self.room === ar, self.lastPreview == -.infinity else {return}
            self.report("未收到同步前置深度，可换定位纸。",ready:false)
        }
    }

    func sessionWasInterrupted(_ session: ARSession) {
        guard session === room else { return }
        cable.stop()
        origin = nil
        report("相机已中断。保存电脑端模型，恢复后重新选区。", ready:false)
    }

    func session(_ session: ARSession, didFailWithError error: Error) {
        guard session === room else { return }
        cable.stop()
        origin = nil
        report("环境跟踪中断，请切换模式重试。" + error.localizedDescription, ready:false)
    }

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        guard active, frontAR, session === room else { return }
        let now = ProcessInfo.processInfo.systemUptime
        readCode(frame.capturedImage, at:now)
        let render = now - lastPreview >= 0.1
        let send = cable.wants(now)
        guard render || send else { return }
        var tracking = false
        var prompt = "慢移手机，先拍到墙角、床沿等清晰特征"
        switch frame.camera.trackingState {
        case .normal:
            tracking = true
            prompt = "对准目标中心，保持手机平稳"
        case .limited(.excessiveMotion):
            prompt = "移动过快，请放慢。当前帧跳过。"
        case .limited(.relocalizing):
            prompt = "返回之前的角度，等待重新定位"
        default: break
        }
        guard let front = frame.capturedDepthData else {return}
        let converted = front.converting(toDepthDataType:kCVPixelFormatType_DepthFloat32)
        let depth = converted.depthDataMap
        let calibration = (converted.cameraCalibrationData ?? front.cameraCalibrationData).map { Calibration($0) }
        let relative = converted.depthDataAccuracy == .relative
        let dt = abs(frame.capturedDepthDataTimestamp-frame.timestamp)
        if !dt.isFinite || dt > 0.035 {
            tracking = false
            prompt = "深度与位姿不同步，当前帧跳过。"
        }
        let rgb = frame.capturedImage
        guard CVPixelBufferGetPlaneCount(rgb)==2,
              CVPixelBufferLockBaseAddress(depth,.readOnly) == kCVReturnSuccess else { return }
        defer { CVPixelBufferUnlockBaseAddress(depth,.readOnly) }
        guard CVPixelBufferLockBaseAddress(rgb,.readOnly) == kCVReturnSuccess else { return }
        defer { CVPixelBufferUnlockBaseAddress(rgb,.readOnly) }
        guard let d = CVPixelBufferGetBaseAddress(depth),
              let luma = CVPixelBufferGetBaseAddressOfPlane(rgb,0),
              let chroma = CVPixelBufferGetBaseAddressOfPlane(rgb,1) else {return}
        let w = CVPixelBufferGetWidth(depth), h = CVPixelBufferGetHeight(depth)
        let rw = CVPixelBufferGetWidth(rgb), rh = CVPixelBufferGetHeight(rgb)
        guard w <= 1280, h <= 1280, w*rh == h*rw else {
            report("前置颜色与深度比例不匹配，请改用定位纸。",ready:false)
            return
        }
        let k = frame.camera.intrinsics
        let tr = frame.camera.transform
        var right = SIMD3<Float>(tr.columns.0.x,tr.columns.0.y,tr.columns.0.z)
        var down = -SIMD3<Float>(tr.columns.1.x,tr.columns.1.y,tr.columns.1.z)
        var forward = -SIMD3<Float>(tr.columns.2.x,tr.columns.2.y,tr.columns.2.z)
        let position = SIMD3<Float>(tr.columns.3.x,tr.columns.3.y,tr.columns.3.z)
        var flip = false
        if frontAR {
            // Recover raw image axes from ARKit's own projection and display
            // transforms, accounting for rotation and front image mirroring.
            let size = frame.camera.imageResolution
            let display = frame.displayTransform(for:.landscapeRight,viewportSize:size)
            let projection = frame.camera.projectionMatrix(for:.landscapeRight,viewportSize:size,zNear:0.01,zFar:10)
            let inv = (projection * frame.camera.viewMatrix(for:.landscapeRight)).inverse
            func ray(_ x: CGFloat,_ y: CGFloat) -> SIMD3<Float> {
                let uv = CGPoint(x:x,y:y).applying(display)
                let p = inv * SIMD4<Float>(Float(2*uv.x-1),Float(1-2*uv.y),0.95,1)
                return SIMD3<Float>(p.x,p.y,p.z)/p.w-position
            }
            let u = CGFloat(k.columns.2.x)/size.width, v = CGFloat(k.columns.2.y)/size.height
            let mid = ray(u,v)
            right = simd_normalize(ray(u+0.25,v)-mid)
            down = simd_normalize(ray(u,v+0.25)-mid)
            forward = simd_normalize(simd_cross(right,down))
            flip = simd_dot(mid,forward) < 0
            if flip {right = -right; forward = -forward}
        }
        let ds = CVPixelBufferGetBytesPerRow(depth)
        let ys = CVPixelBufferGetBytesPerRowOfPlane(rgb,0)
        let cs = CVPixelBufferGetBytesPerRowOfPlane(rgb,1)
        var samples = [UInt16](repeating:0,count:w*h*2)
        var image = [UInt8](repeating:255,count:render ? w*h*4 : 0)
        var mid = [Float]()
        for y in 0..<h {
            let row = d.advanced(by:y*ds).assumingMemoryBound(to:Float.self)
            let v = (2*y+1)*rh/(2*h)
            let yr = luma.advanced(by:v*ys).assumingMemoryBound(to:UInt8.self)
            let uv = chroma.advanced(by:(v/2)*cs).assumingMemoryBound(to:UInt8.self)
            for x in 0..<w {
                let z = row[x], i = y*w+(flip ? w-1-x : x)
                if z >= 0.08 && z <= 0.85 {
                    samples[i*2] = UInt16(z*32000+0.5)
                    if abs(x-w/2)<=3 && abs(y-h/2)<=3 { mid.append(z) }
                }
                let u = (2*x+1)*rw/(2*w), c = u & ~1
                let y0 = Float(yr[u]), cb = Float(uv[c])-128, cr = Float(uv[c+1])-128
                let r = UInt8(clamping:Int(y0+1.402*cr))
                let g = UInt8(clamping:Int(y0-0.344136*cb-0.714136*cr))
                let b = UInt8(clamping:Int(y0+1.772*cb))
                samples[2*i+1] = (UInt16(r>>3)<<11) | (UInt16(g>>2)<<5) | UInt16(b>>3)
                if render { image[4*i] = r; image[4*i+1] = g; image[4*i+2] = b }
            }
        }
        if render {
            lastPreview = now
            mid.sort()
            let z:Float = mid.count >= 10 ? mid[mid.count/2] : 0
            if tracking {prompt = "电脑选「免纸框选」，用鼠标框住目标。背面相机保持无遮挡。"}
            else if case .limited(.insufficientFeatures) = frame.camera.trackingState {prompt = "请保持后摄无遮挡，让它看到有纹理的静止环境。"}
            let thumb = Self.thumbnail(image,width:w,height:h)
            let text = (z>0 ? String(format:"%.0f mm",z*1000) : "中心无深度") + (tracking ? "  ·  跟踪正常" : "  ·  暂停融合")
            let hint = prompt
            DispatchQueue.main.async {
                self.preview = thumb
                self.range = text
                self.status = hint
                self.ready = true
            }
        }
        if send, let origin {
            var pose = [Float]()
            for axis in [right,down,forward,(position-origin.center)*1000] {
                let a = origin.fromWorld*axis
                pose += [a.x,a.y,a.z]
            }
            var camera = [k.columns.0.x,k.columns.1.y,k.columns.2.x,k.columns.2.y,
                          Float(rw),Float(rh),Float(rw)/2,Float(rh)/2]
            if let cal = calibration {camera = [cal.fx,cal.fy,cal.cx,cal.cy,cal.rw,cal.rh,cal.lx,cal.ly]}
            if flip {camera[2] = camera[4]-camera[2];camera[6] = camera[4]-camera[6]}
            cable.sendArea(now:now,seconds:frame.timestamp,width:w,height:h,tracking:tracking,
                           camera:camera,pose:pose,lock:origin.lock,pixels:samples,
                           front:frontAR,relative:relative,lut:calibration?.lut ?? [])
        }
    }
}
