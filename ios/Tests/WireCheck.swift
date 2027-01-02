import Foundation

@main
enum WireCheck {
    static func main() throws {
        let peer = Peer("192.168.10.7:49582","00123456")
        precondition(peer?.hello == Data("DPWIFI1\n00123456".utf8) && peer?.port == 49582)
        precondition(Peer("172.31.4.5:12","12345678") != nil)
        precondition(Peer("172.32.1.1:65000","01234567") == nil)
        precondition(Peer("10.0.0.1:65536","12345678") == nil)
        precondition(Peer("10.0.0.1:77","0000000a") == nil)
        precondition(Peer("127.0.0.1:1","00000000") == nil)
        print("IPv4 peer validation, port, 16-byte handshake OK")
        let scan = Peer(qr:"PH1/H/192.168.10.7:49582/00123456")
        precondition(scan?.ip == peer?.ip && scan?.port == peer?.port && scan?.hello == peer?.hello)
        for invalid in ["PH1/D/192.168.10.7:49582/00123456","PH1/H/10.0.0.2:0/12345678",
                        "PH1/H/127.0.0.1:45678/12345678","PH1/H/10.0.0.2:1000/1234",
                        "PH1/H/8.8.8.8:443/12345678","PH1/H/10.0.0.2:99/12345678/extra",
                        "https://example.org", "PH1/H/10.0.0.2:99/12345678\n"] {
            precondition(Peer(qr:invalid) == nil)
        }
        print("Host QR, leading-zero code and incompatible payload rejection OK")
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
        let plane = [Float](repeating: 0.3, count: 25)
        var speck = plane
        speck[12] = 0.22
        var checks = StableDepth()
        _ = checks.update(plane,columns:5,at:1)
        _ = checks.update(plane,columns:5,at:1.03)
        let old = checks
        precondition(checks.update(speck,columns:5,at:1.06)[12] == 0)
        precondition(checks.update(speck,columns:5,at:1.09)[12] == 0.22)
        checks = old
        speck[13] = 0.22
        precondition(checks.update(speck,columns:5,at:1.06)[12] == 0.22)
        precondition(DepthCheck(valid:169,total:169,mm:320).percent == 100)
        precondition(DepthCheck(valid:33,total:169,mm:320).advice.contains("稀疏"))
        precondition(DepthCheck(valid:0,total:169,mm:0).advice.contains("缺少"))
        precondition(DepthCheck(valid:169,total:169,mm:190).advice.contains("后退"))
        print("Isolated spike, persistent feature, moving edge and live guidance OK")
        print("USB v2, front AR v3, static median, depth jump, missing pixel and time gap OK")
    }
}
