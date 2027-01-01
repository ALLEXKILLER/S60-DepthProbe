# S60 DepthProbe

An iPhone utility for comparing front TrueDepth measurements with and without a mirror. The app captures seven depth frames per group and writes local JSON files with per-frame calibration. It uses SwiftUI and AVFoundation, requires iOS 17 or later, and has no package dependencies.

## 原深感静态采集

本工具对比反射镜与支架复装对深度数据的影响。相机预览下方可以选择 A、B、C，导出文件保留传感器坐标。当前版本仅采集静态深度，无手持跟踪或多帧建模。请通过实物对照评估误差。

1. 在一块平整哑光底板上放置已知高度的测试块。保持同一手机壳、工作距离和照明。
2. A 组用前置相机直接看目标。B 组加镜。C 组卸下再重新装镜。每次对准测试块中央，点击采集，保持静止直至保存完成。
3. 通过「导出」分享当前组最近一次记录，或从「文件」的本机应用目录读取历史记录。检查镜像方向时，以非对称目标为准。

### 编译和安装

- [Actions → Build unsigned iOS IPA](../../actions/workflows/ios.yml) 支持手动运行。在 main 分支点击 Run workflow。成功后从 Artifacts 下载 S60-DepthProbe-unsigned，解压获得 IPA 和 SHA256SUMS.txt。构建产物保留 14 天。
- 使用标准 macOS 运行器为真实 iPhone 构建 arm64 Release 版本。流程无需 Apple 登录，不读取证书。未签名 IPA 仅用于验证构建，安装前需另行签名。
- 默认使用标准 Apple 芯片 Mac。若一直排队，可在手动运行时勾选 Intel Mac 切换到另一组标准机器。两种机器都生成 iPhone 真机用的 arm64 包。
- 在 Mac 上可打开 `ios/DepthProbe.xcodeproj`，选择自己的 Team、唯一的 Bundle Identifier 和带 TrueDepth 的 iPhone 运行。也可从仓库根目录执行 `bash ios/build-unsigned.sh` 复现无签名构建。

### 数据格式与隐私

每份 `TDProbe/1` 文件包含组别、日期与 7 个采样帧。每帧的 `depth` 是按行紧密排列的 Float32 小端米值，经 Base64 编码。忽略无效值，使用 `width` 与 `height` 还原二维数组。标定参数 `cal` 包含参考尺寸、焦距、主点、畸变中心和可用的径向校正表。预览旋转不改变保存的数据。

相机授权用于原深感采集。只在本机保存深度和采集参数，不采集音频或保存彩色照片。深度数据仍可能包含可识别的形状，请勿把私人扫描上传到公开仓库。

[Apple TrueDepth 采集示例](https://developer.apple.com/documentation/avfoundation/streaming-depth-data-from-the-truedepth-camera) · [Apple 真机部署](https://developer.apple.com/documentation/xcode/distributing-apps-to-your-development-devices)
