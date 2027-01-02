import Foundation
import AVFoundation
import UIKit
import Combine
import CoreMotion
import CoreImage
import AudioToolbox

struct OrbitSettings {
    var radius = 268
    var height = 114
    var side = 140
    var auto = true
}
final class DepthEngine: NSObject, ObservableObject, AVCaptureDataOutputSynchronizerDelegate {
    @Published private(set) var preview: UIImage?
    @Published private(set) var status = "正在检查相机"
    @Published private(set) var ready = false
    @Published private(set) var next = 0
    @Published private(set) var info = ""
    @Published private(set) var working = false
    private let queue = DispatchQueue(label: "orbit.capture", qos: .userInitiated)
    private let session = AVCaptureSession()
    private let stream = AVCaptureDepthDataOutput()
    private let color = AVCaptureVideoDataOutput()
    private var sync: AVCaptureDataOutputSynchronizer?
    private let renderer = CIContext()
    private let motion = CMMotionManager()
    private let motionQueue = OperationQueue()
    private var gate = StopGate()
    private var lastPreview = 0.0
    private var config = OrbitSettings()
    private var file: OrbitFile?
    private var index = 0
    private var armedByMotion = false
    private var waitUntil = Double.infinity
    private var burst = [[Float]]()
    private var active = false
    private var warned = false
    private var now: Double { ProcessInfo.processInfo.systemUptime }

    func run() {
        AVCaptureDevice.requestAccess(for: .video) { ok in
            self.queue.async {
                guard ok else {self.report("请在系统设置中允许相机访问。",ready:false);return}
                self.startSession()
            }
        }
    }
    func stop() {
        queue.async {
            self.active = false
            self.motion.stopDeviceMotionUpdates()
            self.session.stopRunning()
            self.waitUntil = .infinity
            self.burst.removeAll()
            self.gate.missed = true
            DispatchQueue.main.async { self.working = false; self.ready = false }
        }
    }
    private func report(_ message: String, ready: Bool) {
        DispatchQueue.main.async { self.status = message; self.ready = ready }
    }
    private func startSession() {
        if active {return}
        if sync == nil {
            guard let device = AVCaptureDevice.default(.builtInTrueDepthCamera, for: .video, position: .front) else {
                report("需要前置原深感相机。",ready:false);return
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
                    if a.width * a.height != b.width * b.height { return a.width * a.height < b.width * b.height }
                    let aw = CMVideoFormatDescriptionGetDimensions(lhs.0.formatDescription).width
                    let bw = CMVideoFormatDescriptionGetDimensions(rhs.0.formatDescription).width
                    return abs(aw - 1920) > abs(bw - 1920)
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
                guard session.canAddOutput(color) else {
                    session.removeOutput(stream);session.removeInput(input)
                    report("无法同步彩色图和深度。",ready:false);return
                }
                color.alwaysDiscardsLateVideoFrames = true
                color.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA]
                session.addOutput(color)
                if let link = color.connection(with: .video), link.isVideoMirroringSupported {
                    link.automaticallyAdjustsVideoMirroring = false
                    link.isVideoMirrored = false
                }
                let coordinator = AVCaptureDataOutputSynchronizer(dataOutputs:[stream,color])
                coordinator.setDelegate(self,queue:queue)
                sync = coordinator
            } catch {
                report(error.localizedDescription,ready:false);return
            }
        }
        motionQueue.maxConcurrentOperationCount = 1
        motion.deviceMotionUpdateInterval = 0.02
        motion.startDeviceMotionUpdates(to:motionQueue) { [weak self] data,_ in
            guard let d = data else {return}
            self?.queue.async { [weak self] in
                guard let self = self else {return}
                let r = d.rotationRate, g = d.gravity, a = d.userAcceleration
                self.gate.update(d.timestamp,rate:r.x*g.x+r.y*g.y+r.z*g.z,
                                 speed:sqrt(r.x*r.x+r.y*r.y+r.z*r.z),
                                 accel:sqrt(a.x*a.x+a.y*a.y+a.z*a.z),gz:g.z)
            }
        }
        active = true
        session.startRunning()
        if index < 38 {report(index == 0 ? "零位插销锁好，放入阶梯柱。调俯角让柱身居中。" : "核对当前孔号，点按继续。",ready:true)}
    }
    func trigger(_ settings: OrbitSettings, expected: Int) {
        queue.async {
            guard self.active, self.index == expected, self.index < 38, self.waitUntil.isInfinite else {return}
            if self.index == 0 {self.config = settings}
            self.arm()
        }
    }
    private func arm(automatically: Bool = false) {
        armedByMotion = automatically
        waitUntil = now + 1.2
        DispatchQueue.main.async {self.working = true;self.status = "确认插销入孔，松手，保持静止…"}
    }
    func reset() {
        queue.async {
            self.file = nil
            self.index = 0
            self.gate.accept()
            self.burst.removeAll()
            self.waitUntil = .infinity
            self.warned = false
            DispatchQueue.main.async { self.next = 0; self.working = false }
            self.report("放回校准柱，回到零位。",ready:self.active)
        }
    }
    func dataOutputSynchronizer(_ synchronizer: AVCaptureDataOutputSynchronizer,
                                didOutput collection: AVCaptureSynchronizedDataCollection) {
        guard active, index < 38,
              let depth = collection.synchronizedData(for:stream) as? AVCaptureSynchronizedDepthData,
              !depth.depthDataWasDropped,
              let sample = collection.synchronizedData(for:color) as? AVCaptureSynchronizedSampleBufferData,
              !sample.sampleBufferWasDropped, let rgb = CMSampleBufferGetImageBuffer(sample.sampleBuffer),
              let cal = depth.depthData.cameraCalibrationData else {return}
        let t = now
        let d = depth.depthData.converting(toDepthDataType:kCVPixelFormatType_DepthFloat32)
        let map = d.depthDataMap
        let w = CVPixelBufferGetWidth(map), h = CVPixelBufferGetHeight(map)
        let image = CIImage(cvPixelBuffer:rgb)
        let recent = gate.last > 0 && abs(t-gate.last) < 0.25
        if t-lastPreview > 0.24 {
            lastPreview = t
            let scale = 640/image.extent.width
            let small = image.transformed(by:CGAffineTransform(scaleX:scale,y:scale))
            if let cg = renderer.createCGImage(small,from:small.extent) {
                let display = UIImage(cgImage:cg,scale:1,orientation:.up)
                let pitch = gate.inclination.map{String(format:"%.1f°",$0)} ?? "待测"
                let accuracy = d.depthDataAccuracy == .absolute ? "绝对深度" : "相对深度"
                let note = "\(w)×\(h) · \(accuracy) · 俯角 \(pitch)"
                DispatchQueue.main.async {self.preview = display;self.info = note}
            }
        }
        if waitUntil.isInfinite {
            guard config.auto, index >= 2 else {return}
            if gate.missed && !warned {
                warned = true
                report("运动异常，请按实际孔号复位，手动确认本孔。",ready:true)
            }
            if recent && gate.singleStep && t-gate.moving > 0.45 {arm(automatically:true)}
            return
        }
        if armedByMotion && (!gate.singleStep || !recent) {
            burst.removeAll()
            waitUntil = .infinity
            gate.missed = true
            DispatchQueue.main.async {self.working = false}
            return
        }
        guard t >= waitUntil, t-gate.moving > 0.9 else {burst.removeAll();return}
        let count = w*h
        var z = [Float](repeating:0,count:count)
        CVPixelBufferLockBaseAddress(map,.readOnly)
        if let source = CVPixelBufferGetBaseAddress(map) {
            let stride = CVPixelBufferGetBytesPerRow(map)
            z.withUnsafeMutableBytes {p in
                for y in 0..<h {memcpy(p.baseAddress!.advanced(by:4*y*w),source.advanced(by:y*stride),4*w)}
            }
        }
        CVPixelBufferUnlockBaseAddress(map,.readOnly)
        if let first = burst.first, first.count != count {burst.removeAll()}
        burst.append(z)
        guard burst.count == 7 else {return}
        var samples = [Float]()
        samples.reserveCapacity(7)
        var hits = 0
        for k in 0..<count {
            samples.removeAll(keepingCapacity:true)
            for frame in burst {
                let v = frame[k]
                if v > 0.06 && v < 0.95 {samples.append(v)}
            }
            if samples.count >= 4 {
                samples.sort()
                z[k] = samples[samples.count/2]
                hits += 1
            } else {z[k] = 0}
        }
        burst.removeAll()
        waitUntil = .infinity
        DispatchQueue.main.async {self.working = false}
        guard hits >= count/200 else {
            gate.missed = true
            report("近处有效深度不足，检查遮挡、光照与距离后手动重拍。",ready:true)
            return
        }
        let k = cal.intrinsicMatrix, size = cal.intrinsicMatrixReferenceDimensions
        let cam = [k.columns.0.x,k.columns.1.y,k.columns.2.x,k.columns.2.y,
                   Float(size.width),Float(size.height),Float(cal.lensDistortionCenter.x),Float(cal.lensDistortionCenter.y)]
        let table = cal.lensDistortionLookupTable ?? Data()
        var lut = [Float](repeating:0,count:table.count/4)
        _ = lut.withUnsafeMutableBytes { table.copyBytes(to:$0) }
        CVPixelBufferLockBaseAddress(rgb,.readOnly)
        let record = z.withUnsafeBytes { p in
            Wire.packet(width:w,height:h,seq:UInt32(index),seconds:t,flags:d.depthDataAccuracy == .absolute ? 0 : 4,
                        camera:cam,lut:lut,depth:p.baseAddress!,pitch:4*w,
                        bgra:CVPixelBufferGetBaseAddress(rgb),rgbWidth:CVPixelBufferGetWidth(rgb),
                        rgbHeight:CVPixelBufferGetHeight(rgb),rgbPitch:CVPixelBufferGetBytesPerRow(rgb))
        }
        CVPixelBufferUnlockBaseAddress(rgb,.readOnly)
        let jpeg = renderer.jpegRepresentation(of:image,colorSpace:CGColorSpaceCreateDeviceRGB(),options:[:]) ?? Data()
        do {
            if index == 0 {
                let pitch = gate.inclination ?? (atan2(Float(config.height-45),Float(config.radius))*180/Float.pi)
                file = try OrbitFile(header:Wire.header(radius:Float(config.radius),height:Float(config.height),
                                                        down:pitch,size:Float(config.side)))
            }
            guard let writer = file else {return}
            try writer.append(Wire.record(record,jpeg:jpeg))
            index += 1
            gate.accept()
            warned = false
            var message = "俯视顺时针只转一孔，插好销，等提示音。"
            if !config.auto || !recent {message = "俯视顺时针转一孔，插销，点按确认。"}
            if index == 1 {message = "取下柱和定位环，放平盖与物体。保持零位。"}
            if index == 37 {message = "再转最后一孔回到零位，补拍闭环。"}
            if index == 38 {
                message = try writer.finish() + "\n已保存，接线后用 Apple 设备导出。"
                file = nil
            }
            let done = index
            let text = message
            DispatchQueue.main.async {
                self.next = done;self.status = text
                AudioServicesPlaySystemSound(done == 38 ? 1005 : 1057)
            }
        } catch {
            file = nil
            index = 0
            DispatchQueue.main.async {self.next = 0}
            report("写入失败。请检查储存空间，重新校准。\n"+error.localizedDescription,ready:true)
        }
    }
}
