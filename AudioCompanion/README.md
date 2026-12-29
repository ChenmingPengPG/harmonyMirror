# PCM投屏助手

这是 [HarmonyMirror](../README.md) 的可选 ARM64 手机端应用。当前工程版本为 1.3.0（`versionCode 5`），包名为 `dev.harmonymirror.audio`，适用于 HarmonyOS 7（API 26.0.0 或更高）。请搭配 macOS 13 或以上系统和 HarmonyMirror 1.3.0 或以上客户端。H.264 投屏、键鼠控制和无声录屏不依赖助手。

## 使用与授权

1. **建立连接** — 用 USB 数据线连接已解锁的手机，开启 USB 调试并授权可信 Mac。调试授权允许电脑读取设备信息、安装应用和控制手机。使用无线调试时，按 Mac 客户端提示填写同一可信网络内手机的调试地址。
2. **首次使用** — 手机打开「PCM投屏助手」，阅读「共享前请了解」及完整隐私政策。选「不同意」仍可查看「连接指南」和「隐私政策」。同意隐私政策后，画面和声音仍须分别获得系统授权。单独打开应用不会启动共享。
3. **共享画面** — 在 Mac 选择 H.265，点击「连接」或「重新连接」。Mac 调起助手后，在手机系统弹窗中选择共享整个屏幕。选择单个应用可能导致反控坐标偏差。Mac 状态栏出现「H.265」表示已解码首帧。
4. **共享声音** — 在 Mac 连接 H.264 或 H.265 画面后点「开启声音」，再在手机点「开始共享声音」并确认系统内录。Mac 显示「声音已连接」后，可播放允许内录的媒体或在 Mac 点「录屏」保存带声音的 MP4。
5. **停止共享** — 切换到其他手机应用时共享可能继续。可从系统通知返回，分别点「停止共享画面」或「停止共享声音」。进入「隐私政策」可「撤回同意并停止助手共享」。要完全断开，请退出 Mac 客户端并在手机关闭调试、撤销授权。

共享内容可能包含通知、聊天和其他敏感信息，请先隐藏隐私内容。助手仅在手机本地保存隐私选择及相应政策版本，卸载或清除应用数据可删除选择。撤回同意不会移除 Mac「影片」文件夹中已保存的录屏，也不会关闭独立的 H.264 或键鼠控制。详见[应用内政策原文](entry/src/main/ets/Privacy.ets)。

## 真机签名与安装

本仓库不提供已签名 HAP 或正式上架下载链接。若手机尚未安装助手，Mac 会在首次使用 H.265 或声音时，通过 HDC 安装兼容的内置 HAP。没有内置包时，可在提示框选择为本机签名的新版 HAP。也可从仓库根目录运行 `HM_AUDIO_HAP="/path/to/entry-default-signed.hap" bash install.sh`，将其内置到本机的 Mac App。

自行签名时，只保留目标手机的一条 USB 调试连接，在手机上确认信任。自动签名会将连接设备的 UDID 登记到华为开发者账号，调试包仅供 Profile 授权的设备使用。请勿公开分享此包或内置它的 Mac App。请使用已在[华为开发者中心](https://developer.huawei.com/consumer/cn/console)完成实名认证、具备调试签名权限的开发者账号。以下两种方式任选其一。

### 命令行方式（无需完整 IDE）

准备 Node.js 22 或更高版本、npm、JDK 21 和[华为 Command Line Tools 26 或更高版本](https://developer.huawei.com/consumer/cn/download/)。退出 Mac 上的「鸿蒙投屏」，把下方路径换成解压后含 `version.txt` 的工具目录，从仓库根目录执行。

```sh
DEVECO_CLI_CLT_PATH="/path/to/command-line-tools" bash install.sh --with-helper
```

安装脚本在临时目录安装 [DevEco CLI](https://developer.huawei.com/consumer/cn/doc/doccenter-deveco-studio/ide-deveco-cli-options/) 1.3.12，并在工程副本中申请调试签名、编译 HAP 和更新 Mac App。原工程的 `build-profile.json5` 保持不变。签名材料由华为工具保存在本机，安装结束会清理临时副本。普通安装可复用已内置且版本兼容的助手。

- 按终端提示按回车，完成浏览器授权。若没有可用团队，请先确认开发者实名认证状态及团队权限。刚完成实名时，可先在已安装的 DevEco CLI 中执行 `devecocli auth logout`，再重新登录。
- 账号有多个团队时，在上述命令前加 `HM_TEAM_ID="团队ID"` 指定目标团队。脚本不会替你选择。

### DevEco Studio 方式

1. 用支持 API 26 的 DevEco Studio 单独打开本目录，等待同步完成。工程配置为 `HarmonyOS`、`phone`，包名为 `dev.harmonymirror.audio`。
2. 连接要调试的手机，打开开发者模式和 USB 调试，在手机上确认信任。进入 **File → Project Structure → Project → Signing Configs**，登录华为开发者账号，勾选 **Automatically generate signature**。若有 **Support HarmonyOS**，一并勾选。确认调试证书与 Profile 覆盖本机和包名。详见[华为自动签名说明](https://developer.huawei.com/consumer/cn/doc/HarmonyOS-Guides/ide-signing-auto)。
3. 选择手机及 `entry`，选 **Build → Build Hap(s)/APP(s) → Build Hap(s)**，在 `entry/build/default/outputs/default/` 下获取 `*-signed.hap`。已配置好签名的工程也可以在 DevEco 终端执行以下命令。

```sh
hvigorw --mode module -p module=entry@default -p product=default -p buildMode=debug assembleHap
# 在仓库根目录运行安装脚本，默认会将上述位置的签名包嵌入 Mac App
cd ..
bash install.sh --no-open
```

未签名的 `*-unsigned.hap` 无法直接装到商用手机。签名材料仅在本地使用，不要提交证书、私钥、Profile、`sign-config.json5` 或 `build-profile.json5` 中由 IDE 生成的个人签名配置。

## 更新与排查

- **提示版本过旧** — Mac 要求手机助手及待安装 HAP 的 `versionCode` 至少为 5。Mac 不自动覆盖手机上已有的应用。开发调试时，先准备好新版签名 HAP，再按需卸载旧助手并在 Mac 重新发起连接。若安装脚本检测到项目构建目录中有旧 HAP，请先重新构建或显式指定新版 `HM_AUDIO_HAP`。
- **没有「开始共享声音」按钮** — 确认已同意助手隐私政策，并从 Mac 点「开启声音」。请求仅生效一次，有效期为两分钟。前次拒绝或过期时，请在 Mac 重新发起请求。
- **安全连接失败** — 确认两端系统时间准确、调试连接有效，且均为兼容版本。重新连接会生成新的临时证书和连接参数。助手不支持明文回退。
- **听不到声音** — 确认手机系统内录权限和后台运行状态，检查 Mac 输出设备。部分应用禁止内录，系统中断或取消后台任务也会停止共享。

## 权限和传输

画面和声音各用一个短期连接请求。Mac 在手机端随机选择 49152–65535 内的端口，用 HDC 反向转发至 Mac 回环地址上的临时端口。手机仅连接 `127.0.0.1`，通过 TLS 1.2 或以上版本校验并比对本次请求的临时证书。Mac 验证手机经加密通道返回的一次性随机值后才接收音视频。证书与随机值随 HDC 启动命令传递，请仅在可信的调试环境中使用。该机制只用于助手通道。

- **H.265** — AVScreenCapture 将画面送到 HEVC 编码器，不启用该采集器的麦克风或内录。视频流以 `HMV1` 和两个 32 位大端整数（显示宽高）开始，每个编码包带 4 字节大端长度和 Annex B 数据，屏幕尺寸变化时重复发送尺寸头。
- **系统声音** — 系统确认内录成功并启动录制类[长时任务](https://developer.huawei.com/consumer/cn/doc/harmonyos-guides/continuous-task/)后，手机发送 4 字节 `HMA1`，接着发送 48 kHz、双声道、16 位小端交错 PCM。

清单只申请 `INTERNET` 和 `KEEP_BACKGROUND_RUNNING`。按[华为系统音频录制示例](https://developer.huawei.com/consumer/cn/doc/HarmonyOS-Guides/implement-system-audio-recording/)，`capturerInfo.source` 中的 `SOURCE_TYPE_MIC` 是必填占位值。实际采用 `playbackCaptureMode` 和 `requestPlaybackCaptureStart()`，不申请麦克风权限，也不启动麦克风。系统会排除提示音、隐私流等[禁止内录的内容](https://developer.huawei.com/consumer/cn/doc/HarmonyOS-Guides/audio-recording-system-audio-overview/)。

## 开发验证与发布包预检

在仓库根目录设置 `DEVECO_CLI_CLT_PATH` 后运行 `bash scripts/test.sh`，会额外执行 ArkTS 音视频会话与隐私流程模拟测试。签名、设备授权、跨端 TLS、硬件编码和后台行为仍需通过真机验证。

准备上架时，使用正式版 SDK 以 Release 模式构建手机端 `assembleApp` 产物。将下方路径替换为实际路径，在仓库根目录选择对应的检查命令。参数是鸿蒙 `.app` 文件，勿选择 Mac 应用目录或调试 HAP。

```sh
export DEVECO_CLI_CLT_PATH="/path/to/command-line-tools"
export JAVA_HOME="$(/usr/libexec/java_home -v 21)"

# 已签名的发布包
/usr/bin/python3 -IB scripts/check-release.py "/path/to/release-signed.app"

# 仅在计划使用云签名时预检未签名的 Release 包
/usr/bin/python3 -IB scripts/check-release.py --allow-unsigned "/path/to/release-unsigned.app"
```

预检会核对 APP 和内嵌 HAP 的完整性、手机模块、版本、权限、构建模式和签名状态。上架使用已签名的 APP 及其发布 Profile。[华为应用市场会拆包并签署 HAP](https://developer.huawei.com/consumer/cn/doc/harmonyos-faqs/appgallery-kit-faq-0005/)，所以 APP 内部的 HAP 可以未签名。`--allow-unsigned` 只允许未签名产物做结构预检，不能跳过损坏签名或调试签名检查。脚本不会申请证书、签名或上传应用，最终以平台审核为准。
