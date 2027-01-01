import SwiftUI

@main
struct DepthProbeApp: App {
    var body: some Scene {
        WindowGroup { CaptureView() }
    }
}

struct CaptureView: View {
    @StateObject private var device = DepthEngine()
    @Environment(\.scenePhase) private var phase
    @State private var group = "A"
    @State private var flip = false
    @State private var help = false
    private let tint = Color(red: 0.43, green: 0.89, blue: 0.81)

    var body: some View {
        GeometryReader { box in
            VStack(spacing: 10) {
                // Leave the case's upper 46 mm free of essential controls.
                Spacer(minLength: box.size.height * 0.30)
                HStack {
                    Text("S60  /  原深感试扫").font(.headline)
                    Spacer()
                    Button("说明") { help = true }.disabled(device.recording)
                }
                Picker("采集组", selection: $group) {
                    Text("A 直扫").tag("A")
                    Text("B 装镜").tag("B")
                    Text("C 重装").tag("C")
                }
                .pickerStyle(.segmented)
                .disabled(device.recording)
                ZStack {
                    RoundedRectangle(cornerRadius: 16).fill(Color.black)
                    if let image = device.preview {
                        Image(uiImage: image)
                            .resizable()
                            .interpolation(.none)
                            .scaledToFit()
                            .rotationEffect(.degrees(flip ? 180 : 0))
                    } else {
                        Text("TrueDepth").font(.title3.monospaced()).foregroundStyle(.secondary)
                    }
                    Circle().stroke(.white, lineWidth: 1.4).frame(width: 24, height: 24)
                    Circle().fill(.white).frame(width: 3, height: 3)
                }
                .frame(height: max(130, box.size.height * 0.245))
                .clipShape(RoundedRectangle(cornerRadius: 16))
                HStack {
                    Text(device.range).font(.system(.subheadline, design: .monospaced))
                    Spacer()
                    Button("旋转预览") { flip.toggle() }.font(.footnote)
                }
                Text(device.status)
                    .font(.footnote)
                    .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                HStack(spacing: 12) {
                    Button {
                        device.capture(group)
                    } label: {
                        Text(device.recording ? "采集中…" : "采集 " + group + " 组")
                            .font(.headline)
                            .foregroundStyle(.black)
                            .frame(maxWidth: .infinity, minHeight: 52)
                            .background(tint, in: RoundedRectangle(cornerRadius: 13))
                    }
                    .disabled(!device.ready || device.recording)
                    .opacity(device.ready && !device.recording ? 1 : 0.5)
                    if let url = device.exports[group] {
                        ShareLink(item: url) {
                            Label("导出", systemImage: "square.and.arrow.up")
                                .padding(.horizontal, 12)
                                .frame(minHeight: 52)
                        }
                        .disabled(device.recording)
                    }
                }
                Text("原始深度坐标　·　不保存彩色照片或音频")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 8)
            .frame(width: box.size.width, height: box.size.height, alignment: .bottom)
        }
        .background(Color(red: 0.045, green: 0.134, blue: 0.184).ignoresSafeArea())
        .preferredColorScheme(.dark)
        .tint(tint)
        .onAppear { device.run() }
        .onChange(of: phase) { _, value in
            if value == .active { device.run() }
            if value == .background { device.stop() }
        }
        .sheet(isPresented: $help) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("静态深度测试").font(.title2.bold())
                    Text("将 Q12 平放在哑光平板上，白圈对准其中心。先在约 30 cm 试拍。暖色较近，黑色表示无值或超出 80–850 mm。")
                    Text("A 直接用前置对准目标。B 安装反射镜，从手机顶边观察。C 拆下再装好。三组都要维持相同构图和光程。")
                    Text("每次点击后预留约 1.2 秒，再采 7 帧。保持静止直至显示保存成功。画面按传感器坐标显示，旋转预览不改变数据。")
                    Text("每组最新文件可用「导出」发送到电脑。历史记录保存在「文件」App 的本机应用目录，可自行移除。Windows 试扫台读取 JSON。")
                    Button("回到试扫") { help = false }.buttonStyle(.borderedProminent)
                }.padding(22)
            }
            .presentationDetents([.medium, .large])
        }
    }
}
