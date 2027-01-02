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
        var room = [UInt16](repeating: 0, count: w*h*2)
        for i in 0..<(w*h) {
            room[i*2] = 24000
            room[i*2+1] = 0xF202
        }
        let object = Wire.area(width:w,height:h,seq:37,seconds:3,tracking:true,
                               camera:[150,150,80,60,160,120,80,60],
                               pose:[1,0,0,0,1,0,0,0,1,0,0,-300],lock:85,pixels:room,
                               front:true,relative:true,lut:[0,0])
        precondition(object.count == 132+w*h*4 && object[20] == 13 && object[64] == 2)
        try object.write(to: URL(fileURLWithPath:CommandLine.arguments[1]+".object"))
        var filter = StableDepth()
        let original: [Float] = [0.300, 0.300, 0.300, .nan]
        _ = filter.update(original, columns: 2, at: 1)
        _ = filter.update([0.301, 0.300, 0.300, 0.300], columns: 2, at: 1.033)
        let result = filter.update([0.299, 0.270, .nan, 0.301], columns: 2, at: 1.066)
        precondition(result[0] == 0.300 && result[1] == 0.270 && result[2].isNaN && result[3] == 0.301)
        precondition(filter.update(original, columns: 2, at: 1.8)[0] == original[0])
        print("USB v2, front AR v3, static median, depth jump, missing pixel and time gap OK")
    }
}
