import Foundation

// Independent ray intersections, millimetres. A fixed 64 x 48 x 72 box, then the initial view again.
@main enum WireCheck {
    static func main() throws {
        var gate = StopGate()
        for n in 0...50 {gate.update(20+Double(n)*0.02,rate:.pi/18,speed:0.18,accel:0,gz:0.259)}
        precondition(gate.singleStep)
        gate.update(21.5,rate:0,speed:0,accel:0,gz:0)
        precondition(!gate.singleStep)
        gate.accept()
        let w = 240, h = 180
        let f: Float = 230, b = Float.pi / 12
        let c = cos(b), s = sin(b)
        var file = Wire.header(radius:268,height:114,down:15,size:110)
        var bgra = [UInt8](repeating:180,count:4*w*h)
        for i in 0..<(w*h) {bgra[i*4] = 80;bgra[i*4+2] = 45}
        for n in 0...37 {
            var z = [Float](repeating:0,count:w*h)
            let angle = Float(max(0,n-1)%36)*Float.pi/18
            let a = sin(angle), d = cos(angle)
            let ox = -268*a, oz = -268*d
            for k in 0..<(w*h) {
                let u = (Float(k%w)+0.5-120)/f, v = (Float(k/w)+0.5-90)/f
                let dy = s+v*c, dz = c-v*s
                var best: Float = 900
                if dy > 0 {
                    let t: Float = 114/dy
                    if hypot(t*u,t*dz-268)<78 {best = t}
                }
                if n==0 {
                    for (r,low,high): (Float,Float,Float) in [(35,0,45),(20,45,90)] {
                        let p = u*u+dz*dz, q = 268*dz
                        let disc = q*q-p*(268*268-r*r)
                        if disc >= 0 {
                            let t = (q-sqrt(disc))/p
                            if 114-t*dy >= low && 114-t*dy <= high {best = min(best,t)}
                        }
                        if dy>0 {
                            let t = (114-high)/dy
                            let rho = hypot(t*u,t*dz-268)
                            if rho < r && rho > 12 {best = min(best,t)}
                        }
                    }
                } else {
                    let dx = u*d+dz*a, forward = dz*d-u*a
                    let x1 = (-32-ox)/dx, x2 = (32-ox)/dx
                    let y1: Float = 42/dy, y2: Float = 114/dy
                    let z1 = (-24-oz)/forward, z2 = (24-oz)/forward
                    let t = max(min(x1,x2),min(y1,y2),min(z1,z2))
                    if t>0 && t<min(max(x1,x2),max(y1,y2),max(z1,z2)) {best = min(best,t)}
                }
                if best < 900 {z[k] = best/1000}
            }
            let packet = z.withUnsafeBytes { depth in
                bgra.withUnsafeBytes { rgb in
                    Wire.packet(width:w,height:h,seq:UInt32(n),seconds:Double(n),flags:0,
                                camera:[f,f,120,90,240,180,120,90],lut:[0,0],depth:depth.baseAddress!,pitch:w*4,
                                bgra:rgb.baseAddress!,rgbWidth:w,rgbHeight:h,rgbPitch:w*4)
                }
            }
            file.append(Wire.record(packet,jpeg:Data()))
        }
        try file.write(to:URL(fileURLWithPath:CommandLine.arguments[1]))
        print("Synthetic orbit 38/38",file.count)
    }
}
