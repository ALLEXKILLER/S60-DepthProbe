import Foundation

// Identical code is exercised on macOS during CI. The supported Apple CPUs are little-endian.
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
    // changes whenever the operator picks a new origin. Depth steps are 1/32 mm for TrueDepth, 1/8 mm for LiDAR.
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
