import Foundation

// Identical code is exercised on macOS during CI. The supported Apple CPUs are little-endian.
struct Peer {
    let ip: String
    let port: UInt16
    let hello: Data
    init?(qr: String) {
        let fields = qr.split(separator:"/", omittingEmptySubsequences:false)
        guard fields.count == 4, fields[0] == "PH1", fields[1] == "H",
              fields[2].utf8.allSatisfy({ (48...57).contains($0) || $0 == 46 || $0 == 58 }) else { return nil }
        self.init(String(fields[2]), String(fields[3]))
    }
    init?(_ address: String, _ pin: String) {
        let parts = address.split(separator:":",omittingEmptySubsequences:false)
        guard parts.count == 2, let port = UInt16(parts[1]), port > 0,
              pin.utf8.count == 8, pin.utf8.allSatisfy({ (48...57).contains($0) }) else {return nil}
        let raw = parts[0].split(separator:".",omittingEmptySubsequences:false)
        let a = raw.compactMap { UInt8($0) }
        guard raw.count == 4, a.count == 4,
              a[0] == 10 || (a[0] == 192 && a[1] == 168) || (a[0] == 172 && (16...31).contains(a[1])) else {return nil}
        self.ip = a.map { String($0) }.joined(separator:".")
        self.port = port
        hello = Data(("DPWIFI1\n" + pin).utf8)
    }
}

enum Wire {
    static let get = Data("S60GET2\n".utf8)
    static func packet(width: Int, height: Int, seq: UInt32, seconds: Double, flags: UInt32,
                       camera: [Float], lut: [Float], depth: UnsafeRawPointer, pitch: Int,
                       bgra: UnsafeRawPointer?, rgbWidth: Int, rgbHeight: Int, rgbPitch: Int) -> Data {
        let withRGB = bgra != nil && rgbWidth * height == rgbHeight * width
        let fields = withRGB ? 2 : 1
        let bytes = width * height * fields * 2
        var result = Data(capacity: 72 + lut.count * 4 + bytes)
        result.append(contentsOf: "S60USB2\n".utf8)
        [UInt32(width), UInt32(height), seq, flags | (withRGB ? 1 : 0)].withUnsafeBytes { result.append(contentsOf: $0) }
        withUnsafeBytes(of: seconds) { result.append(contentsOf: $0) }
        camera.withUnsafeBytes { result.append(contentsOf: $0) }
        [UInt32(lut.count), UInt32(bytes)].withUnsafeBytes { result.append(contentsOf: $0) }
        lut.withUnsafeBytes { result.append(contentsOf: $0) }
        let start = result.count
        result.count += bytes
        result.withUnsafeMutableBytes { (storage: UnsafeMutableRawBufferPointer) in
            let out = storage.baseAddress!.advanced(by: start).assumingMemoryBound(to: UInt16.self)
            for y in 0..<height {
                let row = depth.advanced(by: y * pitch).assumingMemoryBound(to: Float.self)
                let dst = out.advanced(by: y * width * fields)
                let line = bgra?.advanced(by: ((2 * y + 1) * rgbHeight / (2 * height)) * rgbPitch).assumingMemoryBound(to: UInt8.self)
                for x in 0..<width {
                    let z = row[x]
                    dst[fields * x] = z > 0 && z <= 2 ? UInt16(z * 32000 + 0.5) : 0
                    if withRGB, let line = line {
                        let u = 4 * ((2 * x + 1) * rgbWidth / (2 * width))
                        let r = UInt16(line[u+2] >> 3) << 11
                        let g = UInt16(line[u+1] >> 2) << 5
                        let b = UInt16(line[u] >> 3)
                        dst[2*x+1] = r | g | b
                    }
                }
            }
        }
        return result
    }

    // Local camera-to-box axes, then translation in millimetres. The lock id
    // changes whenever the operator picks a new origin. Depth steps are 1/32 mm for TrueDepth.
    static func area(width: Int, height: Int, seq: UInt32, seconds: Double, tracking: Bool,
                     camera: [Float], pose: [Float], lock: UInt32, pixels: [UInt16],
                     front: Bool = false, relative: Bool = false, lut: [Float] = []) -> Data {
        var result = Data("S60USB3\n".utf8)
        let flags: UInt32 = (tracking ? 1 : 17) | (front ? 8 : 0) | (relative ? 4 : 0)
        let fields: [UInt32] = [UInt32(width), UInt32(height), seq, flags]
        fields.withUnsafeBytes { result.append(contentsOf:$0) }
        var time = seconds
        withUnsafeBytes(of: &time) { result.append(contentsOf:$0) }
        camera.withUnsafeBytes { result.append(contentsOf:$0) }
        [UInt32(lut.count),UInt32(pixels.count*2),lock].withUnsafeBytes { result.append(contentsOf:$0) }
        pose.withUnsafeBytes { result.append(contentsOf:$0) }
        lut.withUnsafeBytes { result.append(contentsOf:$0) }
        pixels.withUnsafeBytes { result.append(contentsOf:$0) }
        return result
    }
}

// Never fill a hole from history. Pass through a changing surface or an edge.
// Limit the window to three consecutive depth frames with the same image shape.
struct DepthCheck {
    let percent: Int
    let advice: String
    init(valid: Int, total: Int, mm: Int) {
        percent = 100 * valid / total
        if valid < 10 || mm == 0 { advice = "中心缺少深度，重新对准物体" }
        else if percent < 55 { advice = "中心深度稀疏，略换角度" }
        else if mm < 200 { advice = "稍微后退，留出纸码" }
        else if mm > 450 { advice = "靠近一些，保留两侧纸码" }
        else { advice = "距离合适，确认电脑已识别纸码" }
    }
}

struct StableDepth {
    private var a = [Float]()
    private var b = [Float]()
    private var last = -Double.infinity
    private var columns = 0
    mutating func update(_ input: [Float], columns w: Int, at time: Double) -> [Float] {
        if w != columns || input.count != b.count || time <= last || time - last > 0.085 {
            a = []
            b = []
        }
        last = time
        columns = w
        defer { a = b; b = input }
        guard !a.isEmpty else { return input }
        var result = input
        for i in input.indices {
            let x = a[i], y = b[i], z = input[i]
            // Reject only transient, spatially isolated spikes. Never synthesize missing depth.
            if z >= 0.08 && z <= 0.85 && x >= 0.08 && x <= 0.85 && abs(x-y) < 0.003 &&
                abs(z-y) > 0.016 && i >= w && i+w < input.count && i%w != 0 && i%w != w-1 &&
                abs(input[i-1]-y) < 0.004 && abs(input[i+1]-y) < 0.004 &&
                abs(input[i-w]-y) < 0.004 && abs(input[i+w]-y) < 0.004 {
                result[i] = 0
                continue
            }
            if z >= 0.08 && z <= 0.85 && abs(x-z) <= 0.0025 && abs(y-z) <= 0.0025 && abs(x-y) <= 0.0025 {
                result[i] = max(min(x,y),min(max(x,y),z))
            }
        }
        return result
    }
}
