import Foundation

@main
enum WireCheck {
    static func main() throws {
        let w = 160, h = 120, stride = w + 8
        var depth = [Float](repeating: 0.30, count: stride*h)
        let color = [UInt32](repeating: 0xfff04010, count: stride*h)
        for y in 40..<80 {
            for x in 50..<110 { depth[y*stride+x] = 0.288 }
        }
        depth[0] = .nan
        let packet = depth.withUnsafeBytes { d in
            color.withUnsafeBytes { c in
                Wire.packet(width:w, height:h, seq:17, seconds:1.25, flags:0,
                            camera:[300,300,160,120,320,240,160,120], lut:[0,0],
                            depth:d.baseAddress!, pitch:stride*4, bgra:c.baseAddress!,
                            rgbWidth:w, rgbHeight:h, rgbPitch:stride*4)
            }
        }
        precondition(packet.count == 80+w*h*4 && packet.prefix(8) == Data("S60USB2\n".utf8))
        precondition(Array(packet[80..<88]) == [0,0,2,242,128,37,2,242])
        let i = 80 + (60*w+80)*4
        precondition(packet[i] == 0 && packet[i+1] == 36)
        try packet.write(to: URL(fileURLWithPath:CommandLine.arguments[1]))
        print("Wire v2 fixture validated. Only synthetic input used.")
    }
}
