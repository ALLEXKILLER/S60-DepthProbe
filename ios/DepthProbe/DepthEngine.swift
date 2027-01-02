import Foundation
import AVFoundation
import UIKit
import Combine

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
            if enable && self.active { self.cable.start() }
            else { self.cable.stop() }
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
    private var batch: String?
    private var samples = [Reading]()
    private var nextSample = 0.0
    private var startTime = 0.0
    private var lastPreview = -Double.infinity
    private var lastArrival = 0.0

    func run() {
        queue.async {
            self.active = true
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
                if self.active && self.lastArrival == 0 {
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
        guard active else { return }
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
