import SwiftUI

@main struct ProbeApp: App {
    var body: some Scene { WindowGroup { HandView() } }
}

private struct HandView: View {
    @StateObject private var engine = DepthEngine()
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var free = false
    @State private var steady = true
    @State private var turnIndex = 0
    private let sea = Color(red:0.31, green:0.90, blue:0.75)

    private var optics: some View {
        GeometryReader { g in
            ZStack {
                Color(red:0.027, green:0.05, blue:0.072)
                if let image = engine.preview {
                    // Orient the preview only. Do not resample the calibrated USB buffers.
                    let degrees = (image.size.width > image.size.height ? -90 : 0) + 90 * turnIndex
                    let swap = degrees % 180 != 0
                    Image(uiImage:image).resizable().scaledToFit()
                        .frame(width:swap ? g.size.height:g.size.width,
                               height:swap ? g.size.width:g.size.height)
                        .rotationEffect(.degrees(Double(degrees)))
                        .accessibilityHidden(true)
                } else {
                    ProgressView().controlSize(.large)
                }
                LinearGradient(colors:[.black.opacity(0.50),.clear,.clear,.black.opacity(0.65)],
                               startPoint:.top,endPoint:.bottom).allowsHitTesting(false)
                Image(systemName:"plus").font(.title2.weight(.light))
                    .foregroundStyle(.white).shadow(color:.black,radius:2)
                    .accessibilityHidden(true)
            }.frame(width:g.size.width,height:g.size.height)
        }.ignoresSafeArea()
    }

    private var readout: some View {
        HStack(spacing:9) {
            Image(systemName:"viewfinder").foregroundStyle(sea)
            Text(engine.range).font(.subheadline.monospacedDigit().weight(.semibold))
                .lineLimit(1).minimumScaleFactor(0.76)
        }.padding(.horizontal,16).frame(minHeight:46)
    }
    private var connection: some View {
        Button {
            engine.transmit(!engine.streaming)
        } label: {
            Label(engine.streaming ? "停止传输" : "开启 USB",
                  systemImage:engine.streaming ? "stop.fill" : "cable.connector")
                .font(.headline).frame(minWidth:124,minHeight:36)
        }.disabled(!engine.ready && !engine.streaming)
            .tint(engine.streaming ? .orange : sea)
    }
    private var choice: some View {
        Menu {
            Picker("定位方式",selection:$free) {
                Label("定位纸",systemImage:"qrcode.viewfinder").tag(false)
                Label("免纸框选",systemImage:"viewfinder").tag(true)
            }
            if !free { Toggle("静止处三帧降噪",isOn:$steady) }
        } label: {
            Label(free ? "免纸框选" : "定位纸",systemImage:free ? "viewfinder" : "qrcode.viewfinder")
                .font(.subheadline.bold()).frame(minWidth:91,minHeight:32)
        }.disabled(engine.streaming)
            .accessibilityHint("传输停止时可以更换定位方式")
    }
    private var turn: some View {
        Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration:0.18)) { turnIndex += 1 }
        } label: {
            Image(systemName:"rotate.right").frame(minWidth:28,minHeight:32)
        }.accessibilityLabel("将预览旋转九十度").accessibilityHint("不影响传到电脑的数据")
    }
    @ViewBuilder private var toolbar: some View {
        if #available(iOS 26.0, *), !reduceTransparency {
            GlassEffectContainer(spacing:8) {
                HStack(spacing:12) {
                    choice.buttonStyle(.glass)
                    Spacer(minLength:8)
                    turn.buttonStyle(.glass).buttonBorderShape(.circle)
                }
            }
        } else {
            HStack(spacing:12) {
                choice.buttonStyle(.bordered).buttonBorderShape(.capsule)
                Spacer(minLength:8)
                turn.buttonStyle(.bordered).buttonBorderShape(.circle)
            }
        }
    }
    private var hints: some View {
        VStack(alignment:.leading,spacing:5) {
            HStack(spacing:7) {
                Image(systemName:engine.streaming ? "cable.connector" : "iphone")
                    .foregroundStyle(engine.streaming ? sea : Color.white)
                Text(engine.link).font(.subheadline.bold().monospacedDigit())
                    .lineLimit(2).minimumScaleFactor(0.8)
            }
            Text(free ? engine.status : (engine.ready ? "前置朝向物体，保留两侧纸码。" : engine.status)).font(.footnote).lineLimit(3).minimumScaleFactor(0.80)
        }.padding(.vertical,11).padding(.horizontal,16)
            .background(Color.black.opacity(reduceTransparency ? 0.96:0.62),
                        in:RoundedRectangle(cornerRadius:22,style:.continuous))
    }
    var body: some View {
        ZStack {
            optics
            VStack(spacing:12) {
                toolbar
                Spacer(minLength:16)
                HStack {
                    if #available(iOS 26.0, *), !reduceTransparency {
                        readout.glassEffect(.regular,in:.capsule)
                    } else {
                        readout.background(Color.black.opacity(0.88),in:Capsule())
                    }
                    Spacer(minLength:0)
                }
                hints.frame(maxWidth:.infinity,alignment:.leading)
                if #available(iOS 26.0, *), !reduceTransparency {
                    connection.buttonStyle(.glassProminent).controlSize(.large)
                } else {
                    connection.buttonStyle(.borderedProminent).controlSize(.large).buttonBorderShape(.capsule)
                }
            }.padding(.horizontal,22).padding(.vertical,16)
        }
        .preferredColorScheme(.dark)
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
