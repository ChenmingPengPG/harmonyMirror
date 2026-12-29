# 投屏音频

这是 HarmonyMirror 的可选手机端应用。只投画面和操作手机时无需安装。共享声音需要 HarmonyOS 7（API 26.0.0 或更高）及系统音频内录能力。

## 真机签名与安装

1. 用支持 API 26 的 DevEco Studio 单独打开本目录，等待同步完成。工程配置为 `HarmonyOS`、`phone`，包名为 `dev.harmonymirror.audio`。
2. 连接要调试的手机，打开开发者模式和 USB 调试，在手机上确认信任。进入 **File → Project Structure → Project → Signing Configs**，登录华为开发者账号，勾选 **Automatically generate signature**。若有 **Support HarmonyOS**，一并勾选。确认调试证书与 Profile 覆盖本机和包名。详见[华为自动签名说明](https://developer.huawei.com/consumer/cn/doc/HarmonyOS-Guides/ide-signing-auto)。
3. 选择手机及 `entry`，选 **Build → Build Hap(s)/APP(s) → Build Hap(s)**，在 `entry/build/default/outputs/default/` 下获取 `*-signed.hap`。已配置好签名的工程也可以在 DevEco 终端执行以下命令。

```sh
hvigorw --mode module -p module=entry@default -p product=default -p buildMode=debug assembleHap
# 在仓库根目录运行安装脚本，默认会将上述位置的签名包嵌入 Mac App
cd ..
bash install.sh --no-open
```

也可以使用[华为 DevEco CLI](https://developer.huawei.com/consumer/cn/doc/HarmonyOS-Guides/ide-deveco-cli-options/) 的 `devecocli auth login` 和 `devecocli signature generate --product default` 在独立的工程副本中申请调试签名。使用副本时，在仓库根目录运行 `HM_AUDIO_HAP="/path/to/entry-default-signed.hap" bash install.sh`。不把含设备签名的包上传到 GitHub。

Mac 会在首次点「开启声音」时，检查目标手机，按需通过 HDC 安装并启动助手。未内置 HAP 时会弹出文件选择提示。已有助手时直接启动，不覆盖旧安装。更新助手请先自行卸载旧版再点「开启声音」。

未签名的 `*-unsigned.hap` 无法直接装到商用手机。签名材料仅在本地使用，不要提交证书、私钥、Profile、`sign-config.json5` 或 `build-profile.json5` 中由 IDE 生成的个人签名配置。

## 共享及验证

1. 在 Mac 上通过 USB 或无线 HDC 连接手机，开启投屏音频，等待 Mac 准备好音频通道。
2. 在手机上打开 **投屏音频**，点 **开始共享**，根据系统弹窗确认授权。拒绝授权时应立即结束连接，Mac 不会收到音频。
3. 手机显示「正在共享」后，切换到其他应用播放允许内录的媒体。确认 Mac 能持续听到声音，再从系统通知返回。若系统拒绝或取消录音类长时任务，共享会结束。
4. 点 **停止共享**，或关闭 Mac 端音频。检查声音停止、手机录音状态和长时任务通知消失。断开后需重新在两端开启。

## 权限和传输

手机只连接 `127.0.0.1:39281`。Mac 通过 HDC 反向转发到本机临时端口。系统确认内录成功并启动录制类[长时任务](https://developer.huawei.com/consumer/cn/doc/harmonyos-guides/continuous-task/)后，手机发送 4 字节 `HMA1`，接着连续发送 48 kHz、双声道、16 位小端交错 PCM。手机不落盘。该协议头不验证对端身份，请仅在受信任的设备与调试连接上使用。

清单只申请 `INTERNET` 和 `KEEP_BACKGROUND_RUNNING`。按[华为系统音频录制示例](https://developer.huawei.com/consumer/cn/doc/HarmonyOS-Guides/implement-system-audio-recording/)，`capturerInfo.source` 中的 `SOURCE_TYPE_MIC` 是必填占位值。实际采用 `playbackCaptureMode` 和 `requestPlaybackCaptureStart()`，不申请麦克风权限，也不启动麦克风。系统会排除提示音、隐私流等[禁止内录的内容](https://developer.huawei.com/consumer/cn/doc/HarmonyOS-Guides/audio-recording-system-audio-overview/)。

## 开源 SDK 构建检查

没有华为签名环境时，可复制项目到临时目录，使用 OpenHarmony 7.0 SDK 26.0.0 和 Hvigor 6.26.22 校验 ArkTS 及打包。在副本的 `build-profile.json5` 中把 `runtimeOS` 改为 `OpenHarmony`，设 `compileSdkVersion` 和 `targetSdkVersion` 为字符串 `"26.0.0"`，并把 `entry/src/main/module.json5` 的 `deviceTypes` 改为 `["default"]`。执行上面的 `assembleHap` 命令即可得到未签名校验包。此流程无法验证商用手机的签名、系统弹窗和后台行为。
