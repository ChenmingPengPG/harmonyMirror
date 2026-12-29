# 鸿蒙投屏 · HarmonyMirror

在 Mac 上通过 USB 查看和操作一台鸿蒙真机。可以用鼠标点击、长按、拖动和滚动，用 Mac 输入法写入中文、英文或粘贴文本。仅传画面，不传声音。

**给其他人使用时，请分享完整的安装 ZIP。** 解压后双击 **一键安装.command**，安装成功会自动打开「鸿蒙投屏」。以后从访达的 `~/Applications` 打开即可。安装过程中不需要完整 Xcode、DevEco Studio、Homebrew 或 pip。

## 首次使用

1. **准备手机。** 在「设置 → 关于手机」中连续点击「软件版本」或「HarmonyOS 版本」，按手机提示开启开发者模式。进入「开发人员选项」，打开「USB 调试」。菜单名称可能随系统不同，参见[华为的连接说明](https://developer.huawei.com/consumer/cn/doc/games-guides/games-quickgame-developer-mode-0000002351904357)。
2. **连接 USB。** 用可传输数据的线将手机直连 Mac，保持解锁。若出现连接方式选项，选择「传输文件」。仅对自己信任的电脑允许 USB 调试。首次授权也可能在启动应用后出现。
3. **安装。** 将 ZIP 完整解压到本地可写目录，双击「一键安装.command」。如果缺少 [Apple 命令行工具](https://developer.apple.com/documentation/xcode/installing-the-command-line-tools/)，请在系统窗口确认安装，保留终端窗口，脚本会等待最多 30 分钟。首次安装还要联网获取下表中的组件。
4. **确认连接。** 看到绿色「USB 已连接」和手机画面即可操作。若先打开了应用，再接线或完成授权，点击「重新连接」。

使用 Git 源码或脚本没有执行权限时，可在仓库根目录打开终端，核对来源和脚本后运行以下命令。不要关闭系统安全保护。

```bash
bash install.sh
```

### 使用范围

| 项目 | 说明 |
| --- | --- |
| Mac | 构建目标为 macOS 13 及以上，Apple 芯片或 Intel。需要可用的 Swift 编译器和 Apple 命令行工具中的 Python 3.8+。 |
| 手机 | 面向支持 HDC、UITest 扩展和 USB 调试的 ARM64 鸿蒙真机。一次只连接一台已授权设备。 |
| 实测 | Apple 芯片 Mac、macOS 26.6.2、华为 Mate XT、HarmonyOS 7.0。Intel 仅完成交叉编译和依赖校验。其他机型和系统版本需实机验证。 |
| 限制 | 使用随画面变化推送的半分辨率 JPEG，适合操作和演示。无无线投屏、音频或录屏。受保护窗口可能黑屏或不接受模拟输入。 |

## 操作

| 想做什么 | 在 Mac 上如何操作 |
| --- | --- |
| 点击或长按 | 点击画面，或按住超过 0.55 秒再松开 |
| 滑动 | 在画面里拖动后松开，或上下滚动鼠标和触控板 |
| 输入文字 | 先点手机里的目标输入框，看到光标后，在窗口底部输入或按 ⌘V 粘贴。按 Mac 回车或点「写入手机」写入整段单行文字 |
| 模拟手机回车 | 点右上角「回车」。在聊天软件中这可能直接发送消息 |
| 删除、返回、回桌面 | 点「退格」「返回」「桌面」。输入栏为空时按退格键也能删除手机上的字符 |
| 结束 | 先关闭窗口或按 ⌘Q，等几秒再拔线，便于清理临时组件和 USB 转发 |

**隐私提醒**　输入的文字可能进入手机剪贴板，也会在电脑端作为调试命令参数传递。密码、验证码或密钥请直接在手机上输入。应用使用本机回环地址和 USB 转发画面，不会主动上传或保存屏幕。USB 调试本身授予电脑较高的控制权限，用完可在手机上关闭或撤销授权。

## 安装行为与依赖

安装脚本按当前 Mac 架构编译，在本地签名并验证应用，默认安装到 `~/Applications/鸿蒙投屏.app`。只在应用包内存放运行依赖，不修改 shell 配置，不需要用 sudo 运行。源码包没有附带第三方可执行文件。

| 组件 | 获取和校验方式 |
| --- | --- |
| [OpenHarmony 7.0 Release](https://repo.huaweicloud.com/openharmony/os/7.0-Release/) 的 HDC 3.2.0f 和 USB 库 | 优先复用校验匹配的旧版安装、DevEco Studio 或 PATH 内的工具链。否则通过 HTTPS Range 获取固定 SDK 尾部约 42 MB。先核对片段 SHA-256，再读取指定的四个文件，校验二进制摘要与签名。 |
| [xdevice-devicetest 26.0.0.500](https://mirrors.huaweicloud.com/repository/pypi/simple/xdevice-devicetest/) | 首次下载约 3.3 MB，核对 wheel 文件和 ARM64 组件的 SHA-256。只提取 UITest 扩展与许可文件。 |
| [Apple 命令行工具](https://developer.apple.com/documentation/xcode/installing-the-command-line-tools/) | 已安装时直接使用。由系统负责安装或更新，下载量另计。 |

启动时会向手机的 `/data/local/tmp/` 传送一个本次会话专用的 `hm_*.so` 文件，并通过 UITest 加载。无需安装手机应用。退出时停止本次服务、移除转发并删除临时文件，不替换已有的 `agent.so`。强制拔线或异常退出可能留下手机端服务和临时文件。HDC 自己的共享服务及授权记录由 HDC 管理。

## 常见问题

- **找不到手机**　检查手机是否已解锁、允许 USB 调试、使用数据线。拔掉多余设备。可在终端运行 `"$HOME/Applications/鸿蒙投屏.app/Contents/Resources/tools/hdc" list targets -v`，应只有一行设备状态为 `USB Connected`。
- **服务正在使用**　先关闭其他投屏或 UITest 工具，稍后重连。异常拔线后一直提示占用，可重启手机再连。
- **下载或校验失败**　确认能访问华为云，网络代理允许 HTTPS 分段下载。若源文件发生变化，需要维护者重新核对版本和摘要，不能跳过校验。
- **安装工具弹窗取消或超时**　在「系统设置 → 通用 → 软件更新」完成开发工具安装，再运行脚本。若设备受管理，请按组织的应用安装规定操作。
- **已连接但文字没出现**　确认手机端的输入框已获得焦点，尝试在「设置」搜索框测试。部分应用和安全输入框会拦截模拟输入。

## 更新、卸载和开发

先退出应用，用新版完整目录重新运行安装脚本即可更新。脚本会先在临时目录完成编译和校验，遇到同名的其他应用会停止。卸载时将 `~/Applications/鸿蒙投屏.app` 移到废纸篓即可，Apple 命令行工具仍然保留。

```bash
# 运行不需要手机的测试
bash scripts/test.sh

# 指定安装目录并跳过自动启动
HM_APP_DIR="$PWD/.build" bash install.sh --no-open

# 在已有 Git 标签的仓库中生成面向用户的源码安装包
git archive --format=zip --prefix=HarmonyMirror/ -o HarmonyMirror-1.0.0-macOS.zip v1.0.0
```

维护时请同时核对 [HDC 文档](https://developer.huawei.com/consumer/cn/doc/harmonyos-guides/hdc/) 和 [Hypium 文档](https://developer.huawei.com/consumer/cn/doc/harmonyos-guides/hypium-python-guidelines/)。固定版本、分段范围和校验值位于 [scripts/dependencies.py](scripts/dependencies.py)。升级 SDK 时应先验证整包官方摘要，再比对分段提取的文件与整包解出的文件。第三方许可和声明随安装保存至应用包的 `Contents/Resources/xdevice-LICENSE.txt` 与 `Contents/Resources/tools/NOTICE.txt`。
