# 鸿蒙投屏 · HarmonyMirror

在 Mac 上通过 USB 或 Wi-Fi 查看、操作一台鸿蒙手机，支持 H.264 和 H.265 投屏、Mac 中文输入法、英文直输、粘贴和 MP4 录屏。手机声音是可选项。

**首次使用建议选 USB + H.264。** 投屏、键鼠控制和无声录屏只需安装 Mac 客户端。当前 1.3.0 源码中的 H.265 和系统声音需要手机端 [PCM投屏助手](AudioCompanion/README.md) 1.3.0 或更高版本。源码包不含签名 HAP，暂未提供正式上架下载链接。

## 首次使用

1. 从 GitHub 的 **Code → Download ZIP** 取完整源码包，解压后双击 **一键安装.command**。也可以在仓库根目录执行 `bash install.sh`。如系统提示安装 Apple 命令行工具，请按提示操作并保留终端，脚本最多等 30 分钟。首次安装还需网络下载依赖。
2. 安装成功后自动打开「鸿蒙投屏」。新装优先使用 `/Applications/鸿蒙投屏.app`，没有写入权限或仅有当前用户的旧版本时使用 `~/Applications/鸿蒙投屏.app`。不要关闭系统安全保护。
3. 在手机「设置 → 关于手机」里连续点击「软件版本」或「HarmonyOS 版本」，按提示打开开发者模式。菜单名称可能随系统不同，参见[华为的连接说明](https://developer.huawei.com/consumer/cn/doc/games-guides/games-quickgame-developer-mode-0000002351904357)。
4. 选择下列一种连接方式，保持手机解锁。调试允许电脑读取设备信息、操作手机和安装软件，请只授权可信电脑。用完退出客户端，按需关闭调试并撤销授权。

| 连接 | 手机 | Mac |
| --- | --- | --- |
| USB | 打开「开发人员选项 → USB 调试」，接数据线，按提示允许调试 | 默认尝试连接一台 USB 手机。先开应用再接线时点「连接」 |
| Wi-Fi | 与 Mac 连接同一可信网络，开启「无线调试」，查看手机显示的 IPv4 地址和端口 | 选 Wi-Fi，输入如 `192.168.1.23:45678`，点「连接」或「重新连接」。手机出现授权提示时确认，必要时再试一次 |

切换连接方式后点击「重新连接」才会切换设备。工具不扫描局域网，不代开无线调试，也不会主动断开已存在的 HDC 无线连接。录制时需先停止录屏再切换。

## 选择视频编码

在顶部选择 **H.264** 或 **H.265**，点击「连接」或「重新连接」。状态栏收到第一帧后显示实际编码，并记住成功连接的选择。切换时会结束当前声音共享，录屏中需先停止录制。

| 选项 | 手机端 | 画面与适用场景 |
| --- | --- | --- |
| H.264（首次默认） | 通过 HDC 启动临时采集组件，无需安装手机应用 | 原始屏幕尺寸，目标 30 fps、12 Mbps，适合 USB 与细小文字 |
| H.265（HEVC） | 需 HarmonyOS 7、PCM投屏助手 1.3.0 或以上和手机 HEVC 编码能力 | 手机端直接编码，长边最高 1920 像素，目标 30 fps、6 Mbps，可用于带宽有限的连接 |

编码只在 Mac 上选择。连接 H.265 后，Mac 会启动手机助手。首次使用请先阅读隐私政策，自愿同意后再按系统提示授权共享整个屏幕。只选择单个应用时坐标可能无法对齐。请求有效期为两分钟，超时后请从 Mac 重新发起。拒绝授权或设备不支持时仍可选 H.264。

## 键鼠

| 操作 | 用法 |
| --- | --- |
| 点击、长按、滑动 | 点击投屏画面。按住超过 0.55 秒再松开触发长按。拖动松开后执行滑动，鼠标滚轮或触控板可上下滚动 |
| 直接输入 | 先点手机输入框，确认手机光标位置，再用 Mac 键盘打字。英文短暂合批，中文选词确认后写入。回车可能直接发送消息 |
| 粘贴 | 在「直接输入」中按 ⌘V 发送纯文本。换行和制表符转为空格，不自动发送回车。每次最多 8192 个 UTF-8 字节 |
| 编辑后写入 | 在 Mac 输入栏先编辑，按回车或点「写入手机」整段写入。此模式的回车只提交文字 |
| 导航 | 工具栏可返回、回桌面、退格、模拟手机回车。未选词时 Esc 返回 |
| 退出 | 关闭窗口或按 ⌘Q，等待退出后再拔线，便于保存录屏和清理通道 |

文字通过调试命令写入，可能进入手机剪贴板和本地进程参数。密码、验证码和密钥请直接在手机上输入。仅支持从 Mac 向手机粘贴。

## 录屏和系统声音

- **无声录屏**。默认跟随当前投屏编码，Mac 无法初始化 HEVC 录制时会尝试 H.264，录制时状态栏显示文件编码。连接后点「录屏」，再点「停止录屏」。文件位于访达「影片」内的 `鸿蒙投屏-日期-时间.mp4`。录制以第一帧尺寸为画布，横竖屏切换时等比缩放并留黑边。正常退出、断开时会尝试完成文件写入。
- **系统声音**。需支持系统内录的 HarmonyOS 7 手机和 PCM投屏助手 1.3.0 或以上。先在 Mac 连接画面，点「开启声音」，再在手机助手点「开始共享声音」并按系统提示授权。声音与画面分别授权。软件不更改手机音量，也不采集麦克风。系统可能排除隐私内容及禁止内录的应用。
- **有声录屏**。等 Mac 显示「声音已连接」再点「录屏」。音轨为 AAC、48 kHz、立体声。正在录制时不能切换音源，音频断开会结束本次录制。

共享可能包含通知、聊天或其他敏感内容。切换到其他应用后共享可在后台继续。可在手机助手首页分别停止画面和声音，或在「隐私政策」中点「撤回同意并停止助手共享」。这不会关闭独立运行的 H.264 和调试授权，也不会删除已保存的 Mac 录屏。

**开发者安装助手** — 按[签名说明](AudioCompanion/README.md)准备工具并运行 `bash install.sh --with-helper`，或在 Mac 提示时选择为目标手机签名的新版 HAP。手机缺少助手时，Mac 可通过 HDC 安装已提供的签名包。调试包只供授权设备使用，请勿公开分发调试 HAP 或内置它的 Mac App。

## 环境与验证范围

- **Mac**。macOS 13+，Apple 芯片或 Intel，需 Apple 命令行工具中的 Swift、Python 3.8+ 和系统自带的支持 HTTP/2 的 curl。助手连接还使用系统自带的 `/usr/bin/openssl`。无需 Homebrew、pip 或完整 Xcode。
- **手机**。需要允许 HDC 调试并兼容 UITest 投屏组件的 ARM64 鸿蒙设备。锁屏、安全窗口或受保护内容可能黑屏或拒绝输入。
- **验证范围**。在 Apple 芯片 Mac 和 HarmonyOS 7.0 的 Mate XT 上，1.3.0 通过 USB 实测了隐私提示、H.265 加密投屏、状态更新与停止共享。[查看助手隐私政策](https://pcm-mirror-privacy.solemount65.chatgpt.site/)。1.2.0 曾验证两种编码、手机内录、Mac 播放与 H.264 有声录屏。1.3.0 的声音通道仅完成自动化测试。Wi-Fi 连接管理做了模拟测试，Intel 做了交叉编译检查，尚未完成对应实机测试。

## 实现和依赖

H.264 由华为 xdevice 测试组件提供，Mac 经 HDC 转发访问 gRPC 流。H.265 使用手机端 AVScreenCapture 将画面送到 HEVC 编码器的输入 Surface。H.265 和系统声音各自通过 HDC 反向转发，使用临时证书、随机端口和 TLS 1.2 或以上版本。该加密机制仅覆盖助手通道。两种视频编码都用 VideoToolbox 解码。实际帧率和码率随设备与内容变化。音频和视频按 Mac 单调时钟对齐，网络抖动时无法保证逐帧同步。

| 组件 | 获取与校验 |
| --- | --- |
| [OpenHarmony 7.0 Release](https://repo.huaweicloud.com/openharmony/os/7.0-Release/) 的 HDC 3.2.0f 和 USB 库 | 优先复用校验匹配的旧版安装、DevEco Studio 或 PATH 内的工具链。否则通过 HTTPS Range 获取固定 SDK 尾部约 42 MB。先核对 SHA-256，再提取并校验二进制摘要和签名 |
| [xdevice-devicetest 26.0.0.500](https://mirrors.huaweicloud.com/repository/pypi/simple/xdevice-devicetest/) | 首次下载约 3.3 MB，校验 wheel 与内含的 libscrcpy_server_unix_6.6-20260418.z.so 摘要，提取扩展与许可 |
| [Apple 命令行工具](https://developer.apple.com/documentation/xcode/installing-the-command-line-tools/) | 已安装时直接使用。由系统安装或更新，下载量另计 |

脚本在 Mac 上编译、签名并验证应用，在本地安装运行依赖，不修改 shell 配置。H.264 启动时发送本次会话专用的 `/data/local/tmp/hm_*.so`，正常退出时移除自己的临时文件、服务和转发。如突发拔线，设备端可能残留临时文件或服务。手机助手会保留，用户可以单独卸载。HDC 共享服务和调试授权由 HDC 管理。

## 排查和维护

- **设备找不到**。只保留一台 USB 设备，或核对无线调试地址、端口和授权。使用 `"/Applications/鸿蒙投屏.app/Contents/Resources/tools/hdc" list targets -v` 检查连接，按实际安装位置调整路径。
- **服务占用或首帧超时**。先退出其他投屏或 UITest 工具，确认手机解锁后重连。不同系统中的原生组件可能不兼容。
- **提示更新助手或安全连接失败**。确认两端均为 1.3.0 或更高版本，核对两端系统时间后再从 Mac 发起连接。Mac 不会覆盖旧手机应用或退回明文传输。参见[助手更新与排查](AudioCompanion/README.md#更新与排查)。
- **依赖校验失败**。确认华为云与 HTTPS 分段下载可用。维护者升级依赖时应核对完整包官方摘要、分段和提取文件，勿跳过校验。
- **更新或卸载**。先退出应用，再从新版目录运行安装脚本。卸载时将已安装的 App 移到废纸篓，按需删除手机助手、录屏文件及撤销调试授权。

```bash
bash scripts/test.sh
HM_APP_DIR="$PWD/.build" bash install.sh --no-open
# 为特定已授权的设备制作带投屏助手的本地安装
HM_AUDIO_HAP="/path/to/entry-default-signed.hap" bash install.sh --no-open
```

版本及校验值见 [scripts/dependencies.py](scripts/dependencies.py)。参考 [HDC 文档](https://developer.huawei.com/consumer/cn/doc/harmonyos-guides/hdc/)、[Hypium 文档](https://developer.huawei.com/consumer/cn/doc/harmonyos-guides/hypium-python-guidelines/) 和 [H.264 传输协议说明](https://github.com/taxiao213/hnscrcpy/blob/main/docs/HOS_SCRCPY_PROTOCOL.md)。第三方许可及声明随安装保存至应用包内。
