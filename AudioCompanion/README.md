# 投屏助手

这是 HarmonyMirror 的可选 ARM64 手机端应用。H.264 投屏和反控无需安装。H.265 投屏与系统声音分别授权，需要 HarmonyOS 7（API 26.0.0 或更高）及相应的编码或内录能力。沿用早期版本的包名 `dev.harmonymirror.audio`。

## 真机签名与安装

已有适用于目标手机的签名 HAP，可以直接在 Mac 上选 H.265 连接或点「开启声音」，在提示框选择文件。也可从仓库根目录运行 `HM_AUDIO_HAP="/path/to/entry-default-signed.hap" bash install.sh`，将其内置到本机的 Mac App。

自行签名时，只保留目标手机的一条 USB 调试连接，在手机上确认信任。自动签名会将连接设备的 UDID 登记到华为开发者账号，调试包仅供 Profile 授权的设备使用。请勿公开分享此包或内置它的 Mac App。请使用已在[华为开发者中心](https://developer.huawei.com/consumer/cn/console)完成实名认证、具备调试签名权限的开发者账号。以下两种方式任选其一。

### 命令行方式（无需完整 IDE）

准备 Node.js 22 或更高版本、npm、JDK 21 和[华为 Command Line Tools 26 或更高版本](https://developer.huawei.com/consumer/cn/download/)。退出 Mac 上的「鸿蒙投屏」，把下方路径换成解压后含 `version.txt` 的工具目录，从仓库根目录执行。

```sh
DEVECO_CLI_CLT_PATH="/path/to/command-line-tools" bash install.sh --with-helper
```

安装脚本在临时目录安装 [DevEco CLI](https://developer.huawei.com/consumer/cn/doc/doccenter-deveco-studio/ide-deveco-cli-options/) 1.3.12，并在工程副本中申请调试签名、编译 HAP 和更新 Mac App。原工程的 `build-profile.json5` 保持不变。签名材料由华为工具保存在本机，安装结束会清理临时副本。之后在同一部手机上更新 Mac App，运行普通安装即可复用已内置的助手。

- 按终端提示按回车，完成浏览器授权。若没有可用团队，请先确认开发者实名认证状态及团队权限。刚完成实名时，可先在已安装的 DevEco CLI 中执行 `devecocli auth logout`，再重新登录。
- 账号有多个团队时，在上述命令前加 `HM_TEAM_ID="团队ID"` 指定目标团队。脚本不会替你选择。
- 如果调试设备或签名需要更新，重新签名后请先在手机卸载旧助手，再连接 H.265 或点「开启声音」。请勿将调试包作为通用发行包。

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

### 在手机上安装

Mac 会在首次连接 H.265 或点「开启声音」时，检查目标手机，按需通过 HDC 安装并启动助手。未内置 HAP 时会弹出文件选择提示。已有助手时直接启动，不覆盖旧安装。更新助手请先自行卸载旧版再连接 H.265 或点「开启声音」。

如果连接中断，请先在 Mac 上重新点「开启声音」，再在手机上点「开始共享声音」。

未签名的 `*-unsigned.hap` 无法直接装到商用手机。签名材料仅在本地使用，不要提交证书、私钥、Profile、`sign-config.json5` 或 `build-profile.json5` 中由 IDE 生成的个人签名配置。

## H.265 画面

1. 在 Mac 上选择 H.265 并连接。Mac 自动请求启动手机端编码，手机仅需确认系统录屏授权，无需再选编码或点开始按钮。请选择完整屏幕，以便反控坐标对应整台手机。
2. Mac 显示「H.265」表明已成功解码。需要时另行打开声音，或直接录制无声视频。
3. 在手机点「停止共享画面」或用系统控制结束共享。切换到 H.264 需在 Mac 上选择并重新连接。

手机通过 AVScreenCapture 和 HEVC 编码器采集画面，不启用该采集器的麦克风和内录。手机仅连接本机回环地址。Mac 通过 HDC 将手机 39282 端口反向转发到 Mac 临时端口。视频传输以 `HMV1` 和两个 32 位大端整数（显示宽高）开始，每个编码包带 4 字节大端长度和 Annex B 数据，真机尺寸变化时重复发送尺寸头。仅在受信任的设备和调试连接上使用。

## 系统声音

1. 在 Mac 上通过 USB 或无线 HDC 连接手机，开启投屏助手，等待 Mac 准备好音频通道。
2. 在手机上打开 **投屏助手**，点 **开始共享声音**，根据系统弹窗确认授权。拒绝授权时应立即结束连接，Mac 不会收到音频。
3. 手机显示「正在共享」后，切换到其他应用播放允许内录的媒体。确认 Mac 能持续听到声音，再从系统通知返回。若系统拒绝或取消录音类长时任务，共享会结束。
4. 点 **停止共享声音**，或关闭 Mac 端音频。检查声音停止、手机录音状态和长时任务通知消失。断开后需重新在两端开启。

## 权限和传输

音频仅连接 `127.0.0.1:39281`。Mac 通过 HDC 反向转发到本机临时端口。系统确认内录成功并启动录制类[长时任务](https://developer.huawei.com/consumer/cn/doc/harmonyos-guides/continuous-task/)后，手机发送 4 字节 `HMA1`，接着连续发送 48 kHz、双声道、16 位小端交错 PCM。手机不落盘。该协议头不验证对端身份，请仅在受信任的设备与调试连接上使用。

清单只申请 `INTERNET` 和 `KEEP_BACKGROUND_RUNNING`。按[华为系统音频录制示例](https://developer.huawei.com/consumer/cn/doc/HarmonyOS-Guides/implement-system-audio-recording/)，`capturerInfo.source` 中的 `SOURCE_TYPE_MIC` 是必填占位值。实际采用 `playbackCaptureMode` 和 `requestPlaybackCaptureStart()`，不申请麦克风权限，也不启动麦克风。系统会排除提示音、隐私流等[禁止内录的内容](https://developer.huawei.com/consumer/cn/doc/HarmonyOS-Guides/audio-recording-system-audio-overview/)。

## 开发验证

在仓库根目录设置 `DEVECO_CLI_CLT_PATH` 后运行 `bash scripts/test.sh`，会额外使用华为工具内的 TypeScript 编译器执行 ArkTS 模拟测试。签名、屏幕授权、真机硬件编码与后台行为需通过手机验证。
