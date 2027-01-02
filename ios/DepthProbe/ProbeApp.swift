import SwiftUI

@main struct ProbeApp: App {
    var body: some Scene {WindowGroup {OrbitView()}}
}
struct OrbitView: View {
    @StateObject private var engine = DepthEngine()
    @State private var settings = OrbitSettings()
    @State private var flip = false
    @State private var confirm = false
    @Environment(\.scenePhase) private var phase
    private let mint = Color(red:0.31,green:0.91,blue:0.75)
    private var title: String {
        switch engine.next {
        case 0:return "拍校准柱"
        case 1:return "拍物体  ·  零位"
        case 37:return "回到 00  ·  复拍"
        case 38:return "新一圈"
        default:return String(format:"手动确认  ·  %02d  /  %d°",engine.next-1,(engine.next-1)*10)
        }
    }
    var body: some View {
        GeometryReader { g in
            HStack(spacing:16) {
                ZStack {
                    RoundedRectangle(cornerRadius:20).fill(Color.white.opacity(0.07))
                    if let p = engine.preview {
                        Image(uiImage:p).resizable().scaledToFit().rotationEffect(.degrees(flip ? 180:0))
                    } else {ProgressView()}
                    Circle().stroke(mint.opacity(0.8),style:StrokeStyle(lineWidth:1,dash:[6,5])).padding(35)
                    Image(systemName:"plus").font(.title3).foregroundColor(.white)
                    VStack {
                        HStack {
                            Text("ORBIT   /   03").font(.caption.bold())
                            Spacer()
                            Button {flip.toggle()} label: {Image(systemName:"arrow.triangle.2.circlepath").padding(9)}
                        }
                        Spacer()
                        Text(engine.info).font(.caption.monospacedDigit()).padding(5).background(.black.opacity(0.65)).cornerRadius(8)
                    }.padding(10)
                }.clipShape(RoundedRectangle(cornerRadius:20)).frame(width:g.size.width*0.43)
                VStack(alignment:.leading,spacing:9) {
                    HStack {
                        Text(engine.next == 0 ? "前置 · 零位校准" : (engine.next == 38 ? "本圈已保存" : "下一孔  \(String(format:"%02d",(engine.next-1)%36))"))
                            .font(.title3.bold())
                        Spacer()
                        if engine.next < 38 {
                            Button("重置"){confirm = true}.disabled(engine.working)
                        }
                    }
                    if engine.next == 0 {
                        HStack {
                            Menu("R  \(settings.radius)") {
                                ForEach([244,268,292,316,340,364],id:\.self) {v in Button("\(v) mm"){settings.radius = v}}
                            }
                            Spacer()
                            Menu("H  \(settings.height)") {
                                ForEach([34,54,74,94,114,134,174,194,214,234,254,274,294],id:\.self) {v in Button("\(v) mm"){settings.height = v}}
                            }
                            Spacer()
                            Menu("范围  \(settings.side)") {
                                ForEach([90,110,140,180,220,270,340,390],id:\.self) {v in Button("\(v) mm"){settings.side = v}}
                            }
                        }.font(.subheadline.bold())
                        Toggle("单孔转动后自动拍摄",isOn:$settings.auto).font(.subheadline)
                    } else {
                        ProgressView(value:Double(engine.next-1),total:37)
                        Text("已拍 \(min(engine.next-1,36)) / 36  ·  复拍 \(engine.next == 38 ? 1:0) / 1").font(.subheadline.monospacedDigit())
                    }
                    Text(engine.status).font(.subheadline).lineLimit(4).minimumScaleFactor(0.76).fixedSize(horizontal:false,vertical:true)
                    Spacer(minLength:0)
                    Button {
                        if engine.next == 38 {engine.reset()}
                        else {engine.trigger(settings,expected:engine.next)}
                    } label: {
                        Text(engine.working ? "停稳采集中…" : title).font(.headline)
                            .frame(maxWidth:.infinity,minHeight:48).background(mint).foregroundColor(.black).cornerRadius(14)
                    }.disabled(!engine.ready || engine.working).opacity(engine.ready && !engine.working ? 1:0.5)
                }.padding(.vertical,6).padding(.trailing,8)
            }.frame(height:g.size.height)
        }.padding(12).background(Color(red:0.042,green:0.074,blue:0.09).ignoresSafeArea())
        .preferredColorScheme(.dark).tint(mint)
        .onAppear {UIApplication.shared.isIdleTimerDisabled = true;engine.run()}
        .onChange(of:phase) { value in
            UIApplication.shared.isIdleTimerDisabled = value == .active
            if value == .active {engine.run()} else if value == .background {engine.stop()}
        }
        .alert("重新开始本圈？",isPresented:$confirm) {
            Button("继续",role:.cancel){}
            Button("重新校准",role:.destructive){engine.reset()}
        } message:{Text("未完成的数据将保留为 .partial，无法直接重建。已完成的扫描不受影响。")}
    }
}
