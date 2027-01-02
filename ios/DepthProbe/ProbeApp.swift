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
    @State private var locked = false
    @State private var confirming = false
    @State private var wireless = true
    @State private var pairing = false
    @State private var address = ""
    @State private var pin = ""
    @State private var turnIndex = 0
    private let sea = Color(red:0.31, green:0.90, blue:0.75)

    private var optics: some View {
        GeometryReader { g in
            ZStack {
                Color(red:0.027, green:0.05, blue:0.072)
                if let image = engine.preview {
                    // Orient the preview only. Do not resample the calibrated buffers.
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
            if engine.streaming { engine.transmit(false) }
            else if wireless { pairing = true }
            else { engine.transmit(true) }
        } label: {
            Label(engine.streaming ? "停止传输" : (wireless ? "连接电脑" : "开启 USB"),
                  systemImage:engine.streaming ? "stop.fill" : (wireless ? "wifi" : "cable.connector"))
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
            if !free { Toggle("静止三帧降噪与孤立跳点剔除",isOn:$steady) }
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
    private var signal: some View {
        VStack(alignment:.leading, spacing:6) {
            if !free, let check = engine.check {
                HStack {
                    Text("中心有效深度").font(.caption)
                    Spacer()
                    Text("\(check.percent)%").font(.subheadline.monospacedDigit().bold())
                }
                ProgressView(value:Double(check.percent),total:100)
                    .tint(check.percent < 55 ? Color.orange : sea)
                Text(check.advice).font(.subheadline.weight(.medium))
            } else {
                Text(engine.status).font(.subheadline)
            }
        }.padding(.horizontal,16).padding(.vertical,12)
         .background(Color.black.opacity(reduceTransparency ? 0.98 : 0.68), in:RoundedRectangle(cornerRadius:20))
    }

    private var mounted: some View {
        VStack(spacing:18) {
            HStack {
                Label("握柄模式",systemImage:"lock.fill").font(.headline)
                Spacer()
                Text(wireless ? "Wi-Fi" : "USB").foregroundStyle(sea).font(.subheadline.bold())
            }
            Spacer()
            Text(engine.range).font(.title3.monospacedDigit().bold())
            Text(engine.link).font(.subheadline).multilineTextAlignment(.center)
            Text("在电脑或已授权副屏上控制采集").font(.footnote).foregroundStyle(.secondary)
            Spacer()
            Button("解锁主机") { confirming = true }
                .buttonStyle(.bordered).controlSize(.large).buttonBorderShape(.capsule)
                .confirmationDialog("退出握柄模式？传输会保持开启。",isPresented:$confirming,titleVisibility:.visible) {
                    Button("显示取景和操作按钮") { locked = false }
                    Button("取消",role:.cancel) {}
                }
        }.padding(.horizontal,24).padding(.vertical,20).background(Color.black.ignoresSafeArea())
    }
    private var hints: some View {
        VStack(alignment:.leading,spacing:5) {
            HStack(spacing:7) {
                Image(systemName:engine.streaming ? (wireless ? "wifi" : "cable.connector") : "iphone")
                    .foregroundStyle(engine.streaming ? sea : Color.white)
                Text(engine.link).font(.subheadline.bold().monospacedDigit())
                    .lineLimit(2).minimumScaleFactor(0.8)
            }
            if !free && engine.ready {
                Text(engine.streaming ? "开始采集请看副屏或电脑" : (wireless ? "在电脑点「无线主机」，再连接" : "前置朝向物体，再开启 USB")).font(.footnote)
            }
        }.padding(.vertical,11).padding(.horizontal,16)
            .background(Color.black.opacity(reduceTransparency ? 0.96:0.62),
                        in:RoundedRectangle(cornerRadius:22,style:.continuous))
    }
    var body: some View {
        ZStack {
            if locked && engine.streaming {
                mounted
            } else {
            optics
            VStack(spacing:10) {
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
                signal
                hints.frame(maxWidth:.infinity,alignment:.leading)
                HStack(spacing:10) {
                if engine.streaming {
                    Button { locked = true } label: {
                        Label("握柄",systemImage:"lock").frame(minHeight:36)
                    }.buttonStyle(.bordered).controlSize(.large).buttonBorderShape(.capsule)
                } else {
                    Menu {
                        Picker("数据连接",selection:$wireless) {
                            Label("无线局域网",systemImage:"wifi").tag(true)
                            Label("USB 直连",systemImage:"cable.connector").tag(false)
                        }
                    } label: {
                        Label(wireless ? "Wi-Fi" : "USB",systemImage:wireless ? "wifi" : "cable.connector").frame(minHeight:36)
                    }.buttonStyle(.bordered).controlSize(.large).buttonBorderShape(.capsule)
                }
                if #available(iOS 26.0, *), !reduceTransparency {
                    connection.buttonStyle(.glassProminent).controlSize(.large)
                } else {
                    connection.buttonStyle(.borderedProminent).controlSize(.large).buttonBorderShape(.capsule)
                }
                }
            }.padding(.horizontal,20).padding(.vertical,12)
            }
        }
        .preferredColorScheme(.dark)
        .sheet(isPresented:$pairing) {
            NavigationStack {
                Form {
                    Section("电脑上的「无线主机」") {
                        TextField("电脑地址和端口",text:$address,prompt:Text("192.168.1.8:50120"))
                            .keyboardType(.numbersAndPunctuation).autocorrectionDisabled()
                        SecureField("8 位主机码",text:$pin).keyboardType(.numberPad)
                    }
                    Section {
                        Button("连接并发送画面与深度") {
                            guard let peer = Peer(address,pin) else { return }
                            pairing = false
                            engine.transmit(true,peer:peer)
                        }.disabled(Peer(address,pin) == nil)
                    } footer: {
                        Text("请核对电脑显示的地址、端口和主机码。与安卓副屏的配对码分开。仅限可信 Wi-Fi，传输未加密。首次使用请允许本地网络访问。")
                    }
                }
                .navigationTitle("无线主机").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement:.cancellationAction) { Button("取消") { pairing = false } }
                    ToolbarItemGroup(placement:.keyboard) { Spacer();Button("完成") {
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),to:nil,from:nil,for:nil)
                    } }
                }
            }.presentationDetents([.medium,.large])
        }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true; engine.run(front:free,steady:steady) }
        .onChange(of:engine.streaming) { _, active in if !active { locked = false } }
        .onChange(of:free) { _,_ in engine.run(front:free,steady:steady) }
        .onChange(of:steady) { _,_ in engine.run(front:free,steady:steady) }
        .onChange(of:phase) { _,value in
            UIApplication.shared.isIdleTimerDisabled = value == .active
            if value == .active {engine.run(front:free,steady:steady)}
            else if value == .background {engine.stop()}
        }
    }
}
