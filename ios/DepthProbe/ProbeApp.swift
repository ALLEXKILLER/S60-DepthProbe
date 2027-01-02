import SwiftUI

@main struct ProbeApp: App {
    var body: some Scene { WindowGroup { HandView() } }
}

struct HandView: View {
    @StateObject private var engine = DepthEngine()
    @Environment(\.scenePhase) private var phase
    @State private var free = false
    @State private var steady = true
    @State private var flip = false
    private let mint = Color(red:0.34,green:0.9,blue:0.75)
    var body: some View {
        GeometryReader { g in
            HStack(spacing:20) {
                ZStack {
                    RoundedRectangle(cornerRadius:22).fill(Color.white.opacity(0.06))
                    if let image = engine.preview {
                        Image(uiImage:image).resizable().scaledToFit().rotationEffect(.degrees(flip ? 180 : 0))
                    } else {
                        ProgressView()
                    }
                    Image(systemName:"plus").font(.title2).foregroundStyle(mint)
                    VStack {
                        HStack {
                            Text("HAND    /    3.2").font(.caption.bold())
                            Spacer()
                            Button {flip.toggle()} label: {
                                Image(systemName:"arrow.triangle.2.circlepath").padding(9)
                            }.accessibilityLabel("翻转手机预览")
                        }
                        Spacer()
                        Text(engine.range).font(.caption.monospacedDigit())
                            .padding(7).background(.black.opacity(0.66),in:Capsule())
                    }.padding(10)
                }.clipShape(RoundedRectangle(cornerRadius:22)).frame(width:g.size.width*0.45)
                VStack(alignment:.leading,spacing:10) {
                    Label("前置 TrueDepth",systemImage:"viewfinder").font(.headline)
                    Picker("定位",selection:$free) {
                        Text("定位纸").tag(false)
                        Text("免纸框选").tag(true)
                    }.pickerStyle(.segmented).disabled(engine.streaming)
                    if free {
                        Text("后摄辅助跟踪，须保持后摄无遮挡。").font(.footnote).foregroundStyle(.secondary)
                    } else {
                        Toggle("静止处三帧降噪",isOn:$steady)
                            .font(.subheadline).disabled(engine.streaming)
                    }
                    Text(engine.status).font(.subheadline).lineLimit(3).minimumScaleFactor(0.8)
                    Spacer(minLength:0)
                    Text(engine.link).font(.footnote.monospacedDigit()).foregroundStyle(mint).lineLimit(2)
                    Button {
                        engine.transmit(!engine.streaming)
                    } label: {
                        Text(engine.streaming ? "停止 USB 传输" : "开启 USB 传输")
                            .font(.headline).frame(maxWidth:.infinity,minHeight:48)
                            .foregroundStyle(.black).background(engine.streaming ? Color.orange : mint,in:RoundedRectangle(cornerRadius:14))
                    }.disabled(!engine.ready && !engine.streaming).opacity(engine.ready || engine.streaming ? 1:0.5)
                }.padding(.vertical,4).padding(.trailing,6)
            }.frame(height:g.size.height)
        }.padding(14)
        .background(Color(red:0.041,green:0.067,blue:0.094).ignoresSafeArea())
        .preferredColorScheme(.dark).tint(mint)
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true; engine.run(front:free,steady:steady) }
        .onChange(of:free) { _,_ in engine.run(front:free,steady:steady) }
        .onChange(of:steady) { _,_ in engine.run(front:free,steady:steady) }
        .onChange(of:phase) { _,value in
            UIApplication.shared.isIdleTimerDisabled = value == .active
            if value == .active {engine.run(front:free,steady:steady)}
            else if value == .background {engine.stop()}
        }
    }
}
