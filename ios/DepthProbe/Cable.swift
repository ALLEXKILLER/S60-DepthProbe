import Network
import Foundation
import CoreVideo

// Listener, connection and capture callbacks all run on the capture queue.
final class Cable {
    private let queue: DispatchQueue
    private let report: (String, Bool) -> Void
    private var listener: NWListener?
    private var client: NWConnection?
    private var requested = false
    private var seq: UInt32 = 0
    private var lastFrame = -Double.infinity
    private var lastRate = 0.0
    private var count = 0

    init(queue: DispatchQueue, report: @escaping (String, Bool) -> Void) {
        self.queue = queue
        self.report = report
    }

    private var wireless = false
    func start(_ peer: Peer?) {
        guard listener == nil, client == nil else { return }
        wireless = peer != nil
        if let peer, let port = NWEndpoint.Port(rawValue:peer.port) {
            let params = NWParameters.tcp
            params.requiredInterfaceType = .wifi
            let c = NWConnection(host:NWEndpoint.Host(peer.ip),port:port,using:params)
            client = c
            requested = false
            count = 0
            report("正在连接电脑 · Wi-Fi",true)
            c.stateUpdateHandler = { [weak self,weak c] state in
                guard let self, let c, c === self.client else { return }
                switch state {
                case .ready:
                    self.report("正在核对电脑连接码",true)
                    self.lastRate = ProcessInfo.processInfo.systemUptime
                    c.send(content:peer.hello,completion:.contentProcessed { [weak self,weak c] error in
                        guard let self, let c, c === self.client else { return }
                        if error != nil { self.disconnect();return }
                        self.readRequest(c)
                    })
                case .waiting:
                    self.report("等待 Wi-Fi，请确认本地网络权限及电脑地址",true)
                case .failed, .cancelled:
                    self.disconnect()
                default: break
                }
            }
            c.start(queue:queue)
            return
        }
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: 45678)
        params.allowLocalEndpointReuse = true
        do {
            let server = try NWListener(using: params)
            listener = server
            server.stateUpdateHandler = { [weak self, weak server] state in
                guard let self, let server, server === self.listener else { return }
                switch state {
                case .ready: self.report("等待 Windows 通过 USB 连接", true)
                case .failed(let error):
                    self.stop()
                    self.report("监听失败 · " + error.localizedDescription, false)
                default: break
                }
            }
            server.newConnectionHandler = { [weak self, weak server] connection in
                guard let self, let server, server === self.listener, self.client == nil else {
                    connection.cancel()
                    return
                }
                self.client = connection
                self.requested = false
                self.count = 0
                self.lastRate = ProcessInfo.processInfo.systemUptime
                connection.stateUpdateHandler = { [weak self, weak connection] state in
                    guard let self, let connection, connection === self.client else { return }
                    switch state {
                    case .ready:
                        self.report("电脑已连接，等待深度帧", true)
                        self.readRequest(connection)
                    case .failed, .cancelled: self.disconnect()
                    default: break
                    }
                }
                connection.start(queue: self.queue)
            }
            server.start(queue: queue)
        } catch {
            report("无法开启传输 · " + error.localizedDescription, false)
        }
    }

    private func disconnect() {
        requested = false
        client?.cancel()
        client = nil
        if wireless {
            wireless = false
            report("无线连接中断，请核对地址和主机码后重连",false)
        } else if listener != nil { report("等待 Windows 重新连接", true) }
    }

    func stop() {
        wireless = false
        listener?.cancel()
        listener = nil
        disconnect()
        report("传输已关闭", false)
    }

    private func readRequest(_ c: NWConnection) {
        c.receive(minimumIncompleteLength: Wire.get.count, maximumLength: Wire.get.count) { [weak self, weak c] bytes, _, ended, error in
            guard let self, let c, c === self.client else { return }
            guard error == nil, !ended, bytes == Wire.get else { self.disconnect(); return }
            self.requested = true
        }
    }

    func wants(_ now: Double) -> Bool {
        requested && now - lastFrame >= 1.0 / (wireless ? 10.0 : 18.0)
    }

    func send(seconds: Double, now: Double, width: Int, height: Int, depth: UnsafeRawPointer,
              pitch: Int, video: CVPixelBuffer?, cal: Calibration, flags: UInt32) {
        seq &+= 1
        var rgb: CVPixelBuffer?
        if let video, CVPixelBufferLockBaseAddress(video, .readOnly) == kCVReturnSuccess { rgb = video }
        defer { if let rgb { CVPixelBufferUnlockBaseAddress(rgb, .readOnly) } }
        let frame = Wire.packet(width: width, height: height, seq: seq, seconds: seconds, flags: flags,
                                camera: [cal.fx,cal.fy,cal.cx,cal.cy,cal.rw,cal.rh,cal.lx,cal.ly], lut: cal.lut,
                                depth: depth, pitch: pitch, bgra: rgb.flatMap { CVPixelBufferGetBaseAddress($0).map { UnsafeRawPointer($0) } },
                                rgbWidth: rgb.map { CVPixelBufferGetWidth($0) } ?? 0, rgbHeight: rgb.map { CVPixelBufferGetHeight($0) } ?? 0,
                                rgbPitch: rgb.map { CVPixelBufferGetBytesPerRow($0) } ?? 0)
        deliver(frame, now: now, width: width, height: height)
    }

    func sendArea(now: Double, seconds: Double, width: Int, height: Int, tracking: Bool, camera: [Float],
                  pose: [Float], lock: UInt32, pixels: [UInt16], front: Bool, relative: Bool, lut: [Float]) {
        seq &+= 1
        let frame = Wire.area(width: width, height: height, seq: seq, seconds: seconds, tracking: tracking,
                              camera: camera, pose: pose, lock: lock, pixels: pixels, front: front, relative: relative, lut: lut)
        deliver(frame, now: now, width: width, height: height)
    }

    private func deliver(_ frame: Data, now: Double, width: Int, height: Int) {
        guard let c = client else { return }
        requested = false
        lastFrame = now
        c.send(content: frame, completion: .contentProcessed { [weak self, weak c] error in
            guard let self, let c, c === self.client else { return }
            if error != nil { self.disconnect(); return }
            self.count += 1
            if now - self.lastRate >= 1 {
                let rate = Double(self.count) / (now - self.lastRate)
                let mode = (self.wireless ? "Wi-Fi " : "USB ") + (frame[20] & 1 == 1 ? "彩色 + 深度" : "仅深度")
                self.report(String(format: "%@  ·  %d × %d  ·  %.1f fps", mode, width, height, rate), true)
                self.count = 0
                self.lastRate = now
            }
            self.readRequest(c)
        })
    }
}
