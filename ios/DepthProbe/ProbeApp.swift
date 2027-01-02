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
    @State private var mode = 3
    private var live: Bool {mode != 2}
    private var area: Bool {mode == 1 || mode == 3}
    @State private var group = "A"
    @State private var rotation = 0
    @State private var help = false
    private let tint = Color(red: 0.36, green: 0.90, blue: 0.75)

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Image(systemName: "viewfinder").foregroundStyle(tint)
                Text("DepthProbe").font(.title2.bold())
                Text("V2.1").font(.caption.monospaced().bold()).foregroundStyle(tint)
                Spacer()
                Button("说明") { help = true }
            }
            Picker("采集方式", selection: $mode) {
                Text("前置免纸").tag(3)
                Text("前置纸质").tag(0)
                Text("后置环境").tag(1)
                Text("测量").tag(2)
            }
            .pickerStyle(.segmented)
            .disabled(device.streaming || device.recording)
            GeometryReader { box in
                ZStack {
                    RoundedRectangle(cornerRadius: 19).fill(Color.black)
                    if let image = device.preview {
                        let sideways = rotation % 2 == 1
                        Image(uiImage: image).resizable().interpolation(.none).scaledToFit()
                            .frame(width: sideways ? box.size.height : box.size.width,
                                   height: sideways ? box.size.width : box.size.height)
                            .rotationEffect(.degrees(Double(rotation * 90)))
                    } else {
                        Text(device.status).font(.callout).foregroundStyle(.secondary).padding()
                    }
                    if !area || !device.streaming {
                        Circle().stroke(.black.opacity(0.6),lineWidth:3).frame(width:32,height:32)
                        Circle().stroke(.white, lineWidth: 1.25).frame(width: 32, height: 32)
                        Circle().fill(.white).frame(width: 4, height: 4)
                    }
                }
                .frame(width: box.size.width, height: box.size.height)
                .clipShape(RoundedRectangle(cornerRadius: 19))
            }
            HStack {
                Text(device.range).font(.system(.subheadline, design: .monospaced)).lineLimit(1).minimumScaleFactor(0.7)
                Spacer()
                Button { rotation = (rotation+1)%4 } label: {
                    Label("旋转",systemImage: "rotate.right").font(.subheadline)
                }
            }
            if live {
                HStack(spacing: 9) {
                    Circle().fill(device.streaming ? tint : Color.gray).frame(width: 8, height: 8)
                    Text(device.link).font(.callout.monospacedDigit()).lineLimit(2).minimumScaleFactor(0.78)
                    Spacer()
                }
                .frame(minHeight: 38)
                Text(area ? device.status : (device.ready ? "前置相机朝向物体。用数据线连接电脑，打开 Depth Studio。传输包含彩色画面和深度。" : device.status))
                    .font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    .frame(minHeight: 42)
                Button { device.transmit(!device.streaming) } label: {
                    Label(device.streaming ? "停止传输" : (mode == 1 ? "锁定中心并传输" : "开启 USB 传输"),
                          systemImage: device.streaming ? "stop.fill" : "cable.connector")
                      .font(.headline).foregroundStyle(.black).frame(maxWidth: .infinity, minHeight: 54)
                      .background(device.streaming ? Color.orange : tint, in: RoundedRectangle(cornerRadius: 15))
                }.disabled(!device.streaming && (device.preview == nil || (mode == 1 && !device.ready)))
            } else {
                Picker("组别",selection:$group) {
                    Text("A 组").tag("A")
                    Text("B 组").tag("B")
                    Text("C 组").tag("C")
                }.pickerStyle(.segmented).disabled(device.recording)
                Text(device.status).font(.footnote).frame(maxWidth: .infinity,minHeight: 35,alignment:.leading)
                HStack {
                    Button { device.capture(group) } label: {
                        Text(device.recording ? "采集中…" : "采集 " + group + " 组")
                            .font(.headline).foregroundStyle(.black).frame(maxWidth: .infinity,minHeight:52)
                            .background(tint,in:RoundedRectangle(cornerRadius:14))
                    }.disabled(!device.ready || device.recording)
                    if let url = device.exports[group] {
                        ShareLink(item:url) { Label("导出",systemImage:"square.and.arrow.up").padding(8) }
                           .disabled(device.recording)
                    }
                }
            }
            Text(area ? "USB 发送彩色、深度与相对位姿 · 后台停止" : (live ? "仅限本机回环端口 45678 · 切到后台即停止" : "每组 7 帧 · 仅在手机上保存深度 JSON"))
              .font(.caption2).foregroundStyle(.secondary)
        }
        .padding(.horizontal,20).padding(.vertical,12)
        .background(Color(red:0.039,green:0.089,blue:0.121).ignoresSafeArea())
        .preferredColorScheme(.dark).tint(tint)
        .onAppear { device.run(area:area,front:mode == 3) }
        .onChange(of: mode) { _, value in
            rotation = value == 1 ? 1 : 0
            device.run(area:area,front:value == 3)
        }
        .onChange(of: phase) { _, value in
            if value == .active { device.run(area:area,front:mode == 3) }
            if value == .background { device.stop() }
        }
        .onChange(of: device.streaming) { _, active in UIApplication.shared.isIdleTimerDisabled = active }
        .sheet(isPresented:$help) {
            ScrollView {
                VStack(alignment:.leading,spacing:16) {
                    Text("前置免纸 · 实验").font(.title2.bold())
                    Text("用前置原深感采集物体，后置相机只辅助 ARKit 估计手机运动。免纸时让背面镜头看到固定环境。电脑上冻结并框选目标，再缓慢绕行。不会传输后置图像或人脸锚点。")
                    Text("后置环境").font(.title2.bold())
                    Text("保持目标静止，先扫过有特征的墙角或桌面。跟踪正常后对准目标，点锁定中心并传输。请只在可信的电脑旁使用。")
                    Text("电脑选择环境区域可扫描墙面或床边。缓慢移动手机补足各面，纯白、反光表面可能丢失跟踪。重新锁定前请先导出电脑上的模型。")
                    Text("前置纸质").font(.title2.bold())
                    Text("用可传数据的线连接已信任的 Windows 电脑。先打开电脑端，选择 USB，再点手机的开启传输。保持 App 在前台。")
                    Text("目标保持静止，前置相机朝向目标，从约 30 cm 开始。先在电脑上确认点云，再开始重建。缓慢改变角度，用重叠区域跟踪。")
                    Text("前置纸质模式显示深度预览。旋转预览不改变传输和保存的坐标。黑色代表无深度或超出预览范围。仅向你信任的电脑开启传输。")
                    Text("静态测量保留原有 TDProbe/1 格式。点采集后约 1.2 秒开始记录，请保持静止。可通过「文件」找回以前的测量。")
                    Button("完成") { help = false }.buttonStyle(.borderedProminent)
                }.padding(22)
            }.presentationDetents([.medium,.large])
        }
    }
}
