# DepthProbe 2 · TrueDepth over USB

原生 iPhone 前置原深感采集，供有线点云预览、外部三维重建与静态测量。iOS 17+，需要带前置 TrueDepth 的 iPhone。无第三方包。

## 有线模式

1. 用数据线接入已信任的电脑，打开兼容下方协议的接收端。
2. 允许相机访问，选「USB 直扫」，点「开启 USB 传输」。前置相机直接朝向静止物体。先从约 30 cm 开始，轻缓移动。
3. 保持应用在前台。关闭传输或回到后台后，监听和数据传输结束。传输会包含深度、可用的同步彩色画面、标定参数和时间戳。只连接可信电脑。无需局域网或麦克风。

本仓库提供采集端和协议。有线端口在手机的 IPv4 回环地址监听，电脑通过已配对设备的 USB 多路复用服务访问。回环端口也可能被同一手机上的本地应用访问。手机不自动保存直播，未启用任何云端数据服务。

## 线协议 v2

端口 45678，TCP。每发一次 8 字节 ASCII 请求 `S60GET2\n` 读一帧，然后再请求下一帧。整数、浮点和像素均为小端。头长 72 字节，无对齐填充。帧率由采集、电脑读取速度和链路决定，上限 18 fps。

| 偏移 | 类型 | 内容 |
| ---: | --- | --- |
| 0 | 8 bytes | `S60USB2\n` |
| 8 | 4 × UInt32 | 宽、高、帧号、标志位。位 0 为同步彩色，位 1 为已过滤，位 2 为相对深度 |
| 24 | Float64 | 采样时间，秒 |
| 32 | 8 × Float32 | fx、fy、cx、cy、参考图宽高、畸变中心 x 和 y，按标定参考图的像素单位 |
| 64 | 2 × UInt32 | 正向径向畸变表的浮点数个数、像素区字节数，不含表 |
| 72 | Float32 数组 | Apple lensDistortionLookupTable，可为空 |
| 随后 | 每像素 2 或 4 字节 | 深度 UInt16，每毫米 32 个刻度，无效或超出 2 m 为零。若有彩色则紧跟 RGB565。逐行连续，无行填充 |

预览旋转不修改传输坐标。深度量化步长不能代表传感器精度。输入相机配置不支持匹配彩色帧时只发深度。测试包 WireCheck.bin 由同一编码器在 macOS 上生成，使用带行填充的合成数据。

## 静态测量

关闭传输后可继续使用 A、B、C 三组静态测量。每次采集 7 帧。保存 TDProbe/1 JSON 到本机「文件」目录，内含 Float32 米制深度、标定和时间，无彩色图像或音频。

## 编译

[Actions 手动编译](https://github.com/ALLEXKILLER/S60-DepthProbe/actions/workflows/ios.yml) 使用标准 Mac。可勾选 Intel Mac 切换队列。产物包含未签名的 iPhone arm64 IPA、SHA256SUMS.txt 和合成测试帧，保留 14 天。安装前需用自己的开发身份签名。也可用 Xcode 打开 ios/DepthProbe.xcodeproj。构建脚本为 bash ios/build-unsigned.sh。

[Apple TrueDepth 采集文档](https://developer.apple.com/documentation/avfoundation/streaming-depth-data-from-the-truedepth-camera) · [真机部署](https://developer.apple.com/documentation/xcode/distributing-apps-to-your-development-devices)
