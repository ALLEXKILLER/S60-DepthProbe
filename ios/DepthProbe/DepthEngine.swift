import Foundation
import AVFoundation
import UIKit
import Combine
import ARKit
import simd

// Depth and calibration stay in the sensor's unmirrored coordinate system.
// Swift's Data representation in a JSONEncoder is base64. No color or audio is saved.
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

struct Reading: Encodable {
    let width, height: Int
    let seconds: Double
    let accuracy: String
    let filtered: Bool
    let cal: Calibration
    let depth: Data
}

struct Measurement: Encodable {
    let format = "TDProbe/1"
    let group: String
    let date = ISO8601DateFormatter().string(from: Date())
    let frames: [Reading]
}

final class DepthEngine: NSObject, ObservableObject, AVCaptureDepthDataOutputDelegate, AVCaptureDataOutputSynchronizerDelegate {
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
    func transmit(_ enable: Bool) {
        queue.async {
            if enable && self.active {
                if self.frontAR {
                    self.origin = AreaOrigin(center:.zero,fromWorld:simd_float3x3(diagonal:SIMD3<Float>(1,-1,-1)),
                                             lock:UInt32.random(in:1...UInt32.max))
                } else if self.areaMode {
                    guard let point = self.candidate, ProcessInfo.processInfo.systemUptime - self.lastPreview < 0.5 else {
                        self.report("等待跟踪和中心深度稳定，再次锁定。",ready:false)
                        return
                    }
                    self.origin = AreaOrigin(center:point.center,fromWorld:point.fromWorld,lock:UInt32.random(in:1...UInt32.max))
                }
                self.cable.start()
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
    @Published private(set) var recording = false
    @Published private(set) var exports = [String: URL]()
    private let queue = DispatchQueue(label: "s60.capture", qos: .userInitiated)
    private let session = AVCaptureSession()
    private let stream = AVCaptureDepthDataOutput()
    private var configured = false
    private var active = false
    private var areaMode = false
    private var frontAR = false
    private var room: ARSession?
    private var candidate: AreaOrigin?
    private var origin: AreaOrigin?
    private var batch: String?
    private var samples = [Reading]()
    private var nextSample = 0.0
    private var startTime = 0.0
    private var lastPreview = -Double.infinity
    private var lastArrival = 0.0

    func run(area: Bool, front: Bool) {
        queue.async {
            if self.active && self.areaMode == area && self.frontAR == front {return}
            self.active = true
            self.areaMode = area
            self.frontAR = front
            self.room?.pause()
            self.room?.delegate = nil
            self.room = nil
            self.candidate = nil
            self.origin = nil
            if self.session.isRunning {self.session.stopRunning()}
            DispatchQueue.main.async {
                self.preview = nil
                self.ready = false
                self.range = "等待深度"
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
            self.candidate = nil
            self.origin = nil
            self.cable.stop()
            if self.session.isRunning { self.session.stopRunning() }
            self.batch = nil
            self.samples.removeAll()
            DispatchQueue.main.async {
                self.preview = nil
                self.range = "等待深度"
                self.recording = false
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
        if areaMode {startArea(); return}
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
                        guard dz.width <= 1280, dz.height <= 1280, rgb.width * dz.height == rgb.height * dz.width else { return nil }
                        return (video, depth)
                    }
                }
                let selected = pairs.max { lhs, rhs in
                    let a = CMVideoFormatDescriptionGetDimensions(lhs.1.formatDescription)
                    let b = CMVideoFormatDescriptionGetDimensions(rhs.1.formatDescription)
                    if a.width != b.width { return a.width < b.width }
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
                    stream.setDelegate(self, callbackQueue: queue)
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
                if self.active && !self.areaMode && self.lastArrival == 0 {
                    self.report("没有收到深度帧。检查相机占用，切到后台再返回。", ready: false)
                }
            }
        }
    }

    func capture(_ group: String) {
        queue.async {
            guard self.batch == nil, self.session.isRunning else { return }
            self.samples.removeAll(keepingCapacity: true)
            self.batch = group
            let ticket = ProcessInfo.processInfo.systemUptime
            self.startTime = ticket
            self.nextSample = ticket + 1.2
            DispatchQueue.main.async {
                self.recording = true
                self.status = group + " 组 · 放稳后保持静止 3 秒"
            }
            self.queue.asyncAfter(deadline: .now() + 6) {
                if self.batch != nil && self.startTime == ticket {
                    self.batch = nil
                    self.samples.removeAll()
                    DispatchQueue.main.async {
                        self.recording = false
                        self.status = "采集超时，请检查镜片与相机后重试。"
                    }
                }
            }
        }
    }

    func depthDataOutput(_ output: AVCaptureDepthDataOutput, didOutput data: AVDepthData,
                         timestamp: CMTime, connection: AVCaptureConnection) {
        process(data, timestamp: timestamp, video: nil)
    }

    func dataOutputSynchronizer(_ synchronizer: AVCaptureDataOutputSynchronizer,
                                didOutput collection: AVCaptureSynchronizedDataCollection) {
        guard let depth = collection.synchronizedData(for: stream) as? AVCaptureSynchronizedDepthData,
              !depth.depthDataWasDropped else { return }
        var video: CVPixelBuffer?
        if let sample = collection.synchronizedData(for: color) as? AVCaptureSynchronizedSampleBufferData,
           !sample.sampleBufferWasDropped { video = CMSampleBufferGetImageBuffer(sample.sampleBuffer) }
        process(depth.depthData, timestamp: depth.timestamp, video: video)
    }

    private func process(_ data: AVDepthData, timestamp: CMTime, video: CVPixelBuffer?) {
        guard active && !areaMode else { return }
        let now = ProcessInfo.processInfo.systemUptime
        lastArrival = now
        let render = now - lastPreview >= 0.12
        let take = batch != nil && now >= nextSample
        let send = cable.wants(now)
        guard render || take || send else { return }
        let converted = data.converting(toDepthDataType: kCVPixelFormatType_DepthFloat32)
        let buf = converted.depthDataMap
        guard CVPixelBufferLockBaseAddress(buf, .readOnly) == kCVReturnSuccess else { return }
        defer { CVPixelBufferUnlockBaseAddress(buf, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buf) else { return }
        let width = CVPixelBufferGetWidth(buf)
        let height = CVPixelBufferGetHeight(buf)
        let stride = CVPixelBufferGetBytesPerRow(buf)
        let calibration = converted.cameraCalibrationData ?? data.cameraCalibrationData
        if send, let cal = calibration {
            let flags: UInt32 = (data.isDepthDataFiltered ? 2 : 0) | (data.depthDataAccuracy == .absolute ? 0 : 4)
            cable.send(seconds: timestamp.seconds.isFinite ? timestamp.seconds : now, now: now, width: width,
                       height: height, depth: base, pitch: stride, video: video, cal: Calibration(cal), flags: flags)
        }
        if render {
            lastPreview = now
            let step = max(1, width / 220)
            let w = width / step, h = height / step
            var center = [Float]()
            for row in (height/2 - 5)...(height/2 + 5) {
                let line = base.advanced(by: row * stride).assumingMemoryBound(to: Float.self)
                for col in (width/2 - 5)...(width/2 + 5) {
                    let z = line[col]
                    if z.isFinite && z > 0.08 && z < 0.85 { center.append(z) }
                }
            }
            center.sort()
            let middle: Float = center.isEmpty ? 0.30 : center[center.count / 2]
            var rgb = [UInt8](repeating: 0, count: w*h*4)
            var valid = 0
            for y in 0..<h {
                let line = base.advanced(by: y*step*stride).assumingMemoryBound(to: Float.self)
                for x in 0..<w {
                    let z = line[x*step]
                    let i = 4 * (x + y*w)
                    rgb[i+3] = 255
                    if z.isFinite && z > 0.08 && z < 0.85 {
                        let a = max(0, min(1, (middle + 0.018 - z) / 0.025))
                        rgb[i] = UInt8(21 + 228*a)
                        rgb[i+1] = UInt8(123 + 66*a)
                        rgb[i+2] = UInt8(158 - 72*a)
                        valid += 1
                    }
                }
            }
            let image = Self.thumbnail(rgb, width: w, height: h)
            let distance = center.isEmpty ? "中心无深度" : String(format: "%.0f mm", middle*1000)
            let message = distance + "   ·   范围内 " + String(100*valid/(w*h)) + "%"
            let canCapture = calibration != nil && !center.isEmpty
            DispatchQueue.main.async {
                self.preview = image
                self.range = message
                if !self.recording {
                    if !canCapture { self.status = calibration == nil ? "未收到内参，暂不能保存。" : "调整距离，将测试块对准中心。" }
                    else if !self.ready { self.status = "原深感已就绪" }
                }
                self.ready = canCapture
            }
        }
        guard take, let group = batch, let cal = calibration else { return }
        var packed = Data(capacity: width * height * 4)
        for row in 0..<height {
            packed.append(base.advanced(by: row*stride).assumingMemoryBound(to: UInt8.self), count: width*4)
        }
        let accuracy = data.depthDataAccuracy == .absolute ? "absolute" : "relative"
        let frame = Reading(width: width, height: height, seconds: timestamp.seconds.isFinite ? timestamp.seconds : now,
                            accuracy: accuracy, filtered: data.isDepthDataFiltered, cal: Calibration(cal), depth: packed)
        samples.append(frame)
        nextSample = now + 0.18
        let count = samples.count
        DispatchQueue.main.async { self.status = group + " 组 · 已采 " + String(count) + " / 7 帧" }
        guard count == 7 else { return }
        batch = nil
        let record = Measurement(group: group, frames: samples)
        samples.removeAll()
        let name = "S60_" + group + "_" + String(Int(Date().timeIntervalSince1970)) + ".json"
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let file = folder.appendingPathComponent(name)
        do {
            try JSONEncoder().encode(record).write(to: file, options: .atomic)
            DispatchQueue.main.async {
                self.exports[group] = file
                self.recording = false
                self.status = group + " 组已保存到「文件」中的本机目录。"
            }
        } catch {
            DispatchQueue.main.async {
                self.recording = false
                self.status = "保存失败 · " + error.localizedDescription
            }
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

// The anchor's positive Z points away from the user along the horizontal
// component of the initial gaze. Down follows gravity, independent of phone roll.
private struct AreaOrigin {
    let center: SIMD3<Float>
    let fromWorld: simd_float3x3
    let lock: UInt32
}

extension DepthEngine: ARSessionDelegate {
    private func startArea(){
        let config: ARConfiguration
        if frontAR {
            guard ARFaceTrackingConfiguration.isSupported, ARFaceTrackingConfiguration.supportsWorldTracking else {
                report("本机不支持前置同步定位，请切换前置纸质模式。",ready:false)
                return
            }
            let face = ARFaceTrackingConfiguration()
            face.isWorldTrackingEnabled = true
            config = face
        }else{
            guard ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) else {
                report("此设备不支持后置 LiDAR 场景深度。", ready:false)
                return
            }
            let world = ARWorldTrackingConfiguration()
            world.frameSemantics = [.sceneDepth]
            config = world
        }
        config.worldAlignment = .gravity
        let ar = ARSession()
        ar.delegateQueue = queue
        ar.delegate = self
        room = ar
        lastPreview = -.infinity
        report(frontAR ? "前置对准物体，同时让背面相机看到静止环境。" : "缓慢扫过有纹理的墙角，建立跟踪。", ready:false)
        ar.run(config, options:[.resetTracking,.removeExistingAnchors])
        queue.asyncAfter(deadline:.now()+5) { [weak self, weak ar] in
            guard let self, let ar, self.room === ar, self.lastPreview == -.infinity else {return}
            self.report(self.frontAR ? "未收到同步前置深度，可换前置纸质模式。" : "未收到环境深度，请切换模式重试。",ready:false)
        }
    }

    func sessionWasInterrupted(_ session: ARSession) {
        guard session === room else { return }
        cable.stop()
        origin = nil
        candidate = nil
        report("相机已中断。保存电脑端模型，恢复后重新选区。", ready:false)
    }

    func session(_ session: ARSession, didFailWithError error: Error) {
        guard session === room else { return }
        cable.stop()
        origin = nil
        candidate = nil
        report("环境跟踪中断，请切换模式重试。" + error.localizedDescription, ready:false)
    }

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        guard active, areaMode, session === room else { return }
        let now = ProcessInfo.processInfo.systemUptime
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
        let depth: CVPixelBuffer
        var confidence: CVPixelBuffer?
        var calibration: Calibration?
        var relative = false
        if frontAR {
            guard let front = frame.capturedDepthData else {return}
            let converted = front.converting(toDepthDataType:kCVPixelFormatType_DepthFloat32)
            depth = converted.depthDataMap
            if let data = converted.cameraCalibrationData ?? front.cameraCalibrationData {
                calibration = Calibration(data)
            }
            relative = converted.depthDataAccuracy == .relative
            if abs(frame.capturedDepthDataTimestamp-frame.timestamp)>0.035 {
                tracking = false
                prompt = "前置深度与位姿不同步，当前帧跳过。"
            }
        } else {
            guard let scene = frame.sceneDepth else {return}
            depth = scene.depthMap
            confidence = scene.confidenceMap
        }
        let rgb = frame.capturedImage
        guard CVPixelBufferGetPlaneCount(rgb)==2,
              CVPixelBufferLockBaseAddress(depth,.readOnly) == kCVReturnSuccess else { return }
        defer { CVPixelBufferUnlockBaseAddress(depth,.readOnly) }
        guard CVPixelBufferLockBaseAddress(rgb,.readOnly) == kCVReturnSuccess else { return }
        defer { CVPixelBufferUnlockBaseAddress(rgb,.readOnly) }
        if let confidence, CVPixelBufferLockBaseAddress(confidence,.readOnly) != kCVReturnSuccess { return }
        defer { if let confidence { CVPixelBufferUnlockBaseAddress(confidence,.readOnly) } }
        guard let d = CVPixelBufferGetBaseAddress(depth),
              let luma = CVPixelBufferGetBaseAddressOfPlane(rgb,0),
              let chroma = CVPixelBufferGetBaseAddressOfPlane(rgb,1) else {return}
        let w = CVPixelBufferGetWidth(depth), h = CVPixelBufferGetHeight(depth)
        let rw = CVPixelBufferGetWidth(rgb), rh = CVPixelBufferGetHeight(rgb)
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
        let quality = confidence.flatMap { CVPixelBufferGetBaseAddress($0) }
        let stride = confidence.map { CVPixelBufferGetBytesPerRow($0) } ?? 0
        var samples = [UInt16](repeating:0,count:w*h*2)
        var image = [UInt8](repeating:255,count:render ? w*h*4 : 0)
        var mid = [Float]()
        for y in 0..<h {
            let row = d.advanced(by:y*ds).assumingMemoryBound(to:Float.self)
            let conf = quality?.advanced(by:y*stride).assumingMemoryBound(to:UInt8.self)
            let v = (2*y+1)*rh/(2*h)
            let yr = luma.advanced(by:v*ys).assumingMemoryBound(to:UInt8.self)
            let uv = chroma.advanced(by:(v/2)*cs).assumingMemoryBound(to:UInt8.self)
            for x in 0..<w {
                let z = row[x], i = y*w+(flip ? w-1-x : x)
                if z >= (frontAR ? 0.08 : 0.2) && z <= (frontAR ? 0.85 : 5) && (conf?[x] ?? 1)>0 {
                    samples[i*2] = UInt16(z*(frontAR ? 32000 : 8000)+0.5)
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
            let ready = tracking && z>0
            candidate = nil
            if ready && origin == nil && !frontAR {
                let x = (Float(rw)*0.5-k.columns.2.x)/k.columns.0.x
                let y = (Float(rh)*0.5-k.columns.2.y)/k.columns.1.y
                let target = position + (right*x + down*y + forward)*z
                let vertical = SIMD3<Float>(0,-1,0)
                let flat = SIMD3<Float>(forward.x,0,forward.z)
                let heading = simd_length(flat)>0.05 ? simd_normalize(flat) : SIMD3<Float>(0,0,-1)
                let axes = simd_float3x3(columns:(simd_cross(vertical,heading),vertical,heading))
                candidate = AreaOrigin(center:target,fromWorld:axes.transpose,lock:0)
            }
            if frontAR {
                if tracking {prompt = "前置朝向静止物体，在电脑冻结画面并框选。"}
                else if case .limited(.insufficientFeatures) = frame.camera.trackingState {prompt = "请保持后摄无遮挡，让它看到有纹理的静止环境。"}
            } else if tracking {
                if origin != nil { prompt = "中心已锁定。在电脑选边长并开始，慢移补扫。" }
                else if !ready { prompt = "中心深度不足，请避开玻璃、反光或过远的表面" }
            }
            let thumb = Self.thumbnail(image,width:w,height:h)
            let text = (z>0 ? String(format:"%.2f m",z) : "中心无深度") + (tracking ? "  ·  跟踪正常" : "  ·  暂停融合")
            let hint = prompt
            DispatchQueue.main.async {
                self.preview = thumb
                self.range = text
                self.status = hint
                self.ready = ready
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
