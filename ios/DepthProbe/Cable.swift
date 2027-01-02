import Foundation

// The file appears as .dorbit only after the repeated zero view is durable.
final class OrbitFile {
    private let temp: URL
    private let handle: FileHandle
    init(header: Data) throws {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "")
        temp = docs.appendingPathComponent("Orbit-\(stamp)-\(UUID().uuidString.prefix(4)).partial")
        try header.write(to: temp)
        handle = try FileHandle(forWritingTo: temp)
        _ = try handle.seekToEnd()
    }
    func append(_ record: Data) throws {
        try handle.write(contentsOf: record)
    }
    func finish() throws -> String {
        try handle.synchronize()
        try handle.close()
        let path = temp.deletingPathExtension().appendingPathExtension("dorbit")
        try FileManager.default.moveItem(at: temp, to: path)
        return path.lastPathComponent
    }
}

// Integrate only to detect movement between stops. Reconstruction uses the pin positions.
struct StopGate {
    var yaw = 0.0
    var last = 0.0
    var moving = 0.0
    var missed = false
    var inclination: Float?
    mutating func update(_ time: Double, rate: Double, speed: Double, accel: Double, gz: Double) {
        let dt = time - last
        if last > 0 {
            if dt > 0.20 { missed = true }
            else if abs(rate) > 0.003 { yaw += rate * dt * 180 / .pi }
        }
        last = time
        if speed > 0.035 || accel > 0.03 {
            moving = time
        } else {
            inclination = Float(asin(max(-1,min(1,gz))) * 180 / .pi)
        }
        if yaw > 13.5 || yaw < -3 { missed = true }
    }
    var singleStep: Bool { !missed && yaw > 7.0 && yaw < 13.5 }
    mutating func accept() {
        last = 0
        yaw = 0
        missed = false
    }
}
