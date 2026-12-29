import AppKit
import UniformTypeIdentifiers
import AVFoundation

final class Mirror: NSObject, NSApplicationDelegate, NSTextFieldDelegate {
    private var window: NSWindow!
    private let screen = PhoneView()
    private let status = NSTextField(labelWithString: "准备连接…")
    private let notice = NSTextField(wrappingLabelWithString: "")
    private let transport = NSSegmentedControl(labels: ["USB", "Wi-Fi"], trackingMode: .selectOne,
                                               target: nil, action: nil)
    private let codec = NSSegmentedControl(labels: ["H.264", "H.265"], trackingMode: .selectOne,
                                           target: nil, action: nil)
    private var streamHEVC = false
    private let address = NSTextField()
    private let connect = NSButton()
    private let audioButton = NSButton()
    private let record = NSButton()
    private let mode = NSSegmentedControl(labels: ["直接输入", "编辑后写入"], trackingMode: .selectOne,
                                          target: nil, action: nil)
    private let composer = NSTextField()
    private let direct = DirectInput(frame: .zero)
    private let writeButton = NSButton()
    private let controls = DispatchQueue(label: "phone.input")
    private var serial = ""
    private var video: Bridge?
    private var audio: Bridge?
    private var monitor: AudioMonitor?
    private var pixel: CVPixelBuffer?
    private var recorder: Recorder?
    private var recordingURL: URL?
    private var finalizing = false
    private var quitting = false
    private var reconnect = false
    private var writing = false
    private var active: Bool { pixel != nil && video?.stopping == false }
    private var liveInput: Bool { mode.selectedSegment == 0 }

    func applicationDidFinishLaunching(_ note: Notification) {
        setenv("TMPDIR", FileManager.default.temporaryDirectory.path + "/", 0)
        let menu = NSMenu()
        let app = NSMenu()
        app.addItem(withTitle: "退出鸿蒙投屏", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = app
        let edit = NSMenu(title: "编辑")
        for (label, action, key) in [("剪切", "cut:", "x"), ("复制", "copy:", "c"),
                                     ("粘贴", "paste:", "v"), ("全选", "selectAll:", "a")] {
            edit.addItem(withTitle: label, action: Selector(action), keyEquivalent: key)
        }
        menu.addItem(withTitle: "编辑", action: nil, keyEquivalent: "").submenu = edit
        NSApp.mainMenu = menu

        let available = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1280, height: 820)
        let h = min(700, available.height - 200, (available.width - 90) * 0.70)
        let size = NSRect(x: 0, y: 0, width: round(h / 0.701), height: h+144)
        window = NSWindow(contentRect: size, styleMask: [.resizable,.titled,.closable,.miniaturizable],
                          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "鸿蒙投屏"
        window.minSize = NSSize(width: 750, height: 420)
        window.center()
        let content = window.contentView!
        func button(_ title: String, _ icon: String, _ action: Selector, _ b: NSButton = NSButton()) -> NSButton {
            b.title = title
            b.target = self
            b.action = action
            b.image = NSImage(systemSymbolName: icon, accessibilityDescription: title)
            b.imagePosition = .imageLeading
            b.imageHugsTitle = true
            b.bezelStyle = .rounded
            b.setContentHuggingPriority(.required, for: .horizontal)
            return b
        }
        let back = button("返回", "chevron.left", #selector(goBack))
        let home = button("桌面", "house", #selector(goHome))
        let delete = button("退格", "delete.left", #selector(backspace))
        let enter = button("回车", "return", #selector(enterKey))
        enter.toolTip = "模拟手机回车键，部分应用会直接发送消息"
        _ = button("开启声音", "speaker.wave.2", #selector(toggleAudio), audioButton)
        _ = button("录屏", "record.circle", #selector(toggleRecording), record)
        _ = button("连接", "arrow.clockwise", #selector(connectDevice), connect)
        _ = button("写入手机", "arrow.up.circle", #selector(writeText), writeButton)
        record.toolTip = "保存到 Mac 的「影片」文件夹。需要声音时，请先连接手机端「PCM投屏助手」。"
        audioButton.toolTip = "首次使用会通过 HDC 安装已签名的「PCM投屏助手」，需在手机上确认共享系统声音。"
        status.font = .systemFont(ofSize: 12, weight: .medium)
        status.lineBreakMode = .byTruncatingMiddle
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        notice.alignment = .center
        notice.textColor = .white
        notice.font = .systemFont(ofSize: 15, weight: .medium)
        notice.maximumNumberOfLines = 5
        codec.selectedSegment = UserDefaults.standard.bool(forKey: "hevc") ? 1 : 0
        codec.target = self
        codec.action = #selector(changeCodec)
        codec.toolTip = "选择后点「重新连接」。H.264 可直接投屏，H.265 需要投屏助手和手机录屏授权。"
        transport.selectedSegment = 0
        transport.target = self
        transport.action = #selector(changeTransport)
        address.placeholderString = "无线调试 IP:端口"
        address.toolTip = "与 Mac 连接同一 Wi-Fi，填写手机「开发人员选项 → 无线调试」中的地址和端口。"
        address.target = self
        address.action = #selector(connectDevice)
        address.isHidden = true
        address.widthAnchor.constraint(equalToConstant: 185).isActive = true
        mode.selectedSegment = 0
        mode.target = self
        mode.action = #selector(changeInput)
        composer.placeholderString = "用 Mac 输入或粘贴，按回车写入手机"
        composer.toolTip = "文字可能进入手机剪贴板。密码、验证码请直接在手机输入。"
        composer.bezelStyle = .roundedBezel
        composer.controlSize = .large
        composer.usesSingleLineMode = true
        composer.font = .systemFont(ofSize: 14)
        composer.delegate = self
        composer.target = self
        composer.action = #selector(writeText)
        composer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        writeButton.bezelColor = .controlAccentColor
        direct.toolTip = "中文选词或英文键入后直接写入，⌘V 粘贴。回车可能发送消息。请勿输入密码或验证码。"
        direct.setAccessibilityLabel("直接输入")
        direct.wantsLayer = true
        direct.layer?.cornerRadius = 6
        direct.layer?.borderWidth = 1
        direct.layer?.borderColor = NSColor.separatorColor.cgColor
        direct.heightAnchor.constraint(equalToConstant: 30).isActive = true
        direct.onText = { [weak self] text in self?.inject(text) }
        direct.onKey = { [weak self] key in
            switch key {
            case "enter": self?.enterKey()
            case "backspace": self?.backspace()
            default: self?.goBack()
            }
        }

        let top = NSStackView()
        top.setViews([transport, address, codec, connect], in: .leading)
        top.setViews([audioButton, record], in: .trailing)
        let tools = NSStackView()
        tools.setViews([back, home], in: .leading)
        tools.setViews([status], in: .center)
        tools.setViews([delete, enter], in: .trailing)
        status.alignment = .center
        let bottom = NSStackView(views: [mode, direct, composer, writeButton])
        bottom.distribution = .fill
        mode.setContentHuggingPriority(.required, for: .horizontal)
        direct.setContentHuggingPriority(.defaultLow, for: .horizontal)
        direct.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for view in [top, tools, screen, bottom, notice] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        for row in [top, tools, bottom] {
            row.spacing = 8
            row.alignment = .centerY
            row.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14).isActive = true
            row.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14).isActive = true
        }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: content.topAnchor),
            top.heightAnchor.constraint(equalToConstant: 44),
            tools.topAnchor.constraint(equalTo: top.bottomAnchor),
            tools.heightAnchor.constraint(equalToConstant: 40),
            screen.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            screen.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            screen.topAnchor.constraint(equalTo: tools.bottomAnchor),
            screen.bottomAnchor.constraint(equalTo: bottom.topAnchor),
            bottom.heightAnchor.constraint(equalToConstant: 60),
            bottom.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            notice.centerXAnchor.constraint(equalTo: screen.centerXAnchor),
            notice.centerYAnchor.constraint(equalTo: screen.centerYAnchor),
            notice.widthAnchor.constraint(equalTo: screen.widthAnchor, multiplier: 0.8)
        ])
        screen.focusComposer = { [weak self] in self?.focusInput() }
        screen.performInput = { [weak self] cmd in
            self?.direct.flush()
            self?.direct.clearPending()
            self?.send(cmd)
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        changeInput()
        connectDevice()
    }

    private func info(_ text: String, _ color: NSColor = .secondaryLabelColor) {
        status.stringValue = text
        status.toolTip = text
        status.textColor = color
        notice.stringValue = text
        notice.isHidden = active
    }

    private func refresh() {
        let busy = recorder != nil || finalizing
        audioButton.title = audio == nil ? "开启声音" : (monitor == nil ? "取消等待" : "关闭声音")
        audioButton.isEnabled = active && !busy && audio?.stopping != true
        record.isEnabled = active && !finalizing && (audio == nil || monitor != nil || recorder != nil)
        record.title = finalizing ? "保存中…" : (recorder == nil ? "录屏" : "停止录屏")
        record.bezelColor = recorder == nil ? nil : .systemRed
        let waiting = video != nil && !active && video?.stopping == false
        connect.title = waiting ? "取消连接" : (video == nil ? "连接" : "重新连接")
        connect.isEnabled = !busy && !quitting && !reconnect && ((video == nil && audio == nil) || active || waiting)
        transport.isEnabled = connect.isEnabled && !waiting
        codec.isEnabled = transport.isEnabled
        address.isEnabled = transport.isEnabled
        direct.isEditable = active
        composer.isEnabled = active
        writeButton.isEnabled = active && !writing
        notice.isHidden = active
    }

    private func connected() {
        let kind = serial.contains(":") ? "Wi-Fi" : "USB"
        let audioState = monitor != nil ? " · 声音已连接" : ""
        let format = streamHEVC ? "H.265" : "H.264"
        info("\(kind) · \(format)\(audioState)", .systemGreen)
    }

    @objc private func changeCodec() {
        if active && streamHEVC != (codec.selectedSegment == 1) {
            info("当前 \(streamHEVC ? "H.265" : "H.264") · 点「重新连接」切换编码")
        } else if active {
            connected()
        } else {
            info(codec.selectedSegment == 1 ? "H.265 需要投屏助手，请连接后在手机确认共享画面。" :
                 "请点击「连接」开始 H.264 投屏。")
        }
    }

    @objc private func changeTransport() {
        address.isHidden = transport.selectedSegment == 0
        if address.isHidden && active { focusInput() }
        if !address.isHidden { window.makeFirstResponder(address) }
        if !active {
            info(address.isHidden ? "连接已授权的手机后，点击「连接」。" :
                 "请在手机开启无线调试，填写 IP 地址和端口，然后点击「连接」。")
        }
    }

    @objc private func connectDevice() {
        if let session = video, !active, !session.stopping, !reconnect {
            session.stop()
            refresh()
            info("已取消连接。")
            return
        }
        openVideo()
    }

    private func openVideo(package: URL? = nil) {
        guard recorder == nil, !finalizing, !quitting, !reconnect, connect.isEnabled else { return }
        if transport.selectedSegment == 1 && address.stringValue.trimmingCharacters(in: .whitespaces).isEmpty {
            info("请填写手机无线调试地址，例如 192.168.1.23:45678。", .systemOrange)
            window.makeFirstResponder(address)
            return
        }
        if video != nil {
            reconnect = true
            stopSession()
            return
        }
        let session = Bridge()
        video = session
        let hevc = codec.selectedSegment == 1
        streamHEVC = hevc
        refresh()
        let wireless = transport.selectedSegment == 1
        var args = hevc ? ["--hevc"] : []
        if wireless { args.append(address.stringValue) }
        if let package = package, hevc { args += ["--hap", package.path] }
        info(hevc ? "正在连接 H.265，请在手机系统弹窗中确认共享整个屏幕。" :
             (wireless ? "正在连接 Wi-Fi…" : "正在连接 USB 设备…"))
        do {
            try session.start(args, read: { [self] input in
                try Bridge.frames(input, hevc: hevc) { device, frame, image, time, size in
                    DispatchQueue.main.sync {
                        guard !session.stopping, !self.quitting, !self.reconnect, session === self.video else { return }
                        let first = self.pixel == nil
                        self.screen.phoneSize = size
                        self.pixel = frame
                        self.screen.frameImage = image
                        if first {
                            UserDefaults.standard.set(hevc, forKey: "hevc")
                            self.serial = device
                            self.refresh()
                            self.connected()
                            self.focusInput()
                        }
                        do { try self.recorder?.video(frame, at: time) }
                        catch { self.recordingError(error) }
                    }
                }
            }, ended: { [self] error in
                guard session === video else { return }
                video = nil
                clearSession()
                if !session.stopping && !quitting && !reconnect {
                    if hevc && error == "AUDIO_APP_REQUIRED" {
                        info("H.265 需要投屏助手，也可选择 H.264 直接连接。")
                        choosePackage(forVideo: true)
                    } else {
                        info(error.isEmpty ? "投屏已断开，请重新连接。" : error, .systemOrange)
                    }
                }
                afterStop()
            })
            // A valid SPS header alone does not mean the decoder produced a picture.
            DispatchQueue.main.asyncAfter(deadline: .now() + (hevc ? 130 : 30)) { [weak self, weak session] in
                guard let self = self, let session = session, session === self.video,
                      !session.stopping, self.pixel == nil else { return }
                session.stop()
                self.info("未收到可显示的视频帧，请检查手机并重新连接。", .systemOrange)
            }
        } catch {
            video = nil
            info("无法启动投屏，请重新安装。", .systemOrange)
            refresh()
        }
    }

    private func clearSession() {
        direct.clearPending()
        composer.stringValue = ""
        writing = false
        pixel = nil
        screen.frameImage = nil
        screen.phoneSize = nil
        serial = ""
        if recorder != nil { finishRecording() }
        audio?.stop()
        refresh()
    }

    private func stopSession() {
        clearSession()
        if audio == nil { video?.stop() }
        info("正在断开…")
    }

    private func afterStop() {
        guard audio == nil, video == nil, !finalizing else { return }
        if quitting { NSApp.reply(toApplicationShouldTerminate: true) }
        else if reconnect {
            reconnect = false
            refresh()
            connectDevice()
        }
    }

    @objc private func toggleAudio() {
        if let session = audio {
            session.stop()
            refresh()
            return
        }
        startAudio()
    }

    private func startAudio(package: URL? = nil) {
        guard active, recorder == nil, audio == nil else { return }
        let session = Bridge()
        audio = session
        var playbackFailed = false
        refresh()
        info("正在检查并安装投屏助手…")
        do {
            var arguments = ["--audio", serial]
            if let package = package { arguments.append(package.path) }
            try session.start(arguments, read: { [self] input in
                guard Bridge.line(input) == "READY" else { return }
                DispatchQueue.main.async {
                    if !session.stopping {
                        self.info("请在手机「PCM投屏助手」点击「开始共享声音」并授权。")
                    }
                }
                Bridge.audioFrames(input) { [self] data, now in
                    guard session === self.audio, !session.stopping, self.active else { return }
                    do {
                        if self.monitor == nil {
                            self.monitor = try AudioMonitor()
                            self.refresh()
                            self.connected()
                        }
                        if let time = try self.monitor?.enqueue(data, received: now) {
                            do { try self.recorder?.audio(data, at: time) }
                            catch { self.recordingError(error) }
                        }
                    } catch {
                        playbackFailed = true
                        session.stop()
                    }
                }
            }, ended: { [self] error in
                guard session === audio else { return }
                monitor = nil
                audio = nil
                if recorder != nil { finishRecording() }
                if reconnect || quitting { video?.stop() }
                else if active {
                    if playbackFailed { info("无法播放手机声音，请检查 Mac 输出设备。", .systemOrange) }
                    else if session.stopping { connected() }
                    else if error == "AUDIO_APP_REQUIRED" {
                        connected()
                        choosePackage(forVideo: false)
                    }
                    else { info(error.isEmpty ? "手机音频已断开。" : "音频：\(error)", .systemOrange) }
                }
                refresh()
                afterStop()
            })
        } catch {
            audio = nil
            refresh()
            info("音频启动失败，请重新安装。", .systemOrange)
        }
    }

    private func choosePackage(forVideo: Bool) {
        let alert = NSAlert()
        alert.messageText = forVideo ? "H.265 投屏需要「PCM投屏助手」" : "首次开启声音需要「PCM投屏助手」"
        alert.informativeText = "需要在手机上安装「PCM投屏助手」1.3.0 或以上版本。已安装请确认版本并重新连接。开发者也可选取为该手机签名的 HAP。取消后仍可使用 H.264 无声投屏和录屏。"
        alert.addButton(withTitle: "选择签名 HAP…")
        alert.addButton(withTitle: "安装说明")
        alert.addButton(withTitle: "取消")
        let source = video
        alert.beginSheetModal(for: window) { [self] response in
            if response == .alertFirstButtonReturn {
                let panel = NSOpenPanel()
                panel.allowedContentTypes = [UTType(filenameExtension: "hap") ?? .data]
                panel.prompt = "安装到手机"
                panel.beginSheetModal(for: window) { result in
                    if result == .OK, let url = panel.url, source === self.video {
                        if forVideo { self.openVideo(package: url) }
                        else { self.startAudio(package: url) }
                    }
                }
            } else if response == .alertSecondButtonReturn,
                      let url = Bundle.main.url(forResource: "音频安装说明", withExtension: "txt") {
                NSWorkspace.shared.open(url)
            }
        }
    }

    @objc private func toggleRecording() {
        if recorder != nil { finishRecording(); return }
        guard let current = pixel, active, !finalizing, audio == nil || monitor != nil else { return }
        do {
            let dir = try FileManager.default.url(for: .moviesDirectory, in: .userDomainMask,
                                                  appropriateFor: nil, create: true)
            let date = DateFormatter()
            date.dateFormat = "yyyyMMdd-HHmmss-SSS"
            let url = dir.appendingPathComponent("鸿蒙投屏-\(date.string(from: Date())).mp4")
            let writer = try Recorder(url: url, audio: monitor != nil, hevc: streamHEVC)
            try writer.video(current, at: CMClockGetTime(CMClockGetHostTimeClock()))
            recordingURL = url
            recorder = writer
            refresh()
            let track = writer.writingHEVC ? "H.265" : "H.264"
            info("正在录屏 · \(track) · \(monitor == nil ? "无声" : "含系统声音")", .systemRed)
        } catch { recordingError(error) }
    }

    private func finishRecording() {
        guard let writer = recorder, let url = recordingURL else { return }
        recorder = nil
        recordingURL = nil
        finalizing = true
        refresh()
        writer.finish { [self] error in
            DispatchQueue.main.async {
                self.finalizing = false
                self.refresh()
                if let error = error { self.recordingError(error) }
                else if self.active { self.info("已存至影片 / \(url.lastPathComponent)") }
                self.afterStop()
            }
        }
    }

    private func recordingError(_ error: Error) {
        recorder = nil
        recordingURL = nil
        info("录屏失败：\(error.localizedDescription)", .systemOrange)
        refresh()
    }

    private func focusInput() {
        if active { window.makeFirstResponder(liveInput ? direct : composer) }
    }

    @objc private func changeInput() {
        direct.flush()
        direct.clearPending()
        direct.isHidden = !liveInput
        composer.isHidden = liveInput
        writeButton.isHidden = liveInput
        focusInput()
    }

    @objc private func goBack() { send("uitest uiInput keyEvent Back") }
    @objc private func goHome() { send("uitest uiInput keyEvent Home") }
    @objc private func backspace() { send("uitest uiInput keyEvent 2055") }
    @objc private func enterKey() { send("uitest uiInput keyEvent 2054") }
    @objc private func writeText() {
        guard active, !writing, !composer.stringValue.isEmpty else { return }
        let text = composer.stringValue
        writing = true
        refresh()
        inject(text) { [weak self] ok in
            guard let self = self else { return }
            self.writing = false
            if ok && self.composer.stringValue == text { self.composer.stringValue = "" }
            self.refresh()
            self.focusInput()
        }
    }

    private func inject(_ text: String, completion: ((Bool) -> Void)? = nil) {
        // Never place user-provided shell syntax in a command. Do not translate a paste into Enter.
        let plain = String(text.map { $0.isNewline || $0 == "\t" ? " " : $0 })
        guard !plain.isEmpty, !plain.utf8.contains(0), plain.utf8.count <= 8192 else {
            info("单次写入限 8192 字节，请分段粘贴。", .systemOrange)
            completion?(false)
            return
        }
        let encoded = Data(plain.utf8).base64EncodedString()
        send("uitest uiInput text \"$(echo \(encoded) | base64 -d)\"", completion: completion)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.deleteBackward(_:)), textView.string.isEmpty {
            backspace()
            return true
        }
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            goBack()
            return true
        }
        return false
    }

    private func send(_ command: String, completion: ((Bool) -> Void)? = nil) {
        guard active, let session = video else { NSSound.beep(); return }
        let device = serial
        controls.async {
            guard session.task.isRunning, DispatchQueue.main.sync(execute: {
                self.active && self.video === session && !self.quitting && !self.reconnect
            }) else { return }
            let task = Process(), pipe = Pipe()
            task.executableURL = Bundle.main.resourceURL!.appendingPathComponent("tools/hdc")
            task.arguments = ["-t", device, "shell", command]
            task.standardOutput = pipe
            task.standardError = pipe
            var ok = false
            do {
                try task.run()
                DispatchQueue.global().asyncAfter(deadline: .now() + 6) {
                    if task.isRunning { task.terminate() }
                }
                let reply = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                task.waitUntilExit()
                let expected = command.hasPrefix("uitest") ? "No Error" :
                    (command.hasPrefix("uinput -T -c") ? "click coordinate:" : "smoothTimeMs:")
                ok = task.terminationStatus == 0 && reply.contains(expected)
            } catch { ok = false }
            let success = ok
            DispatchQueue.main.async {
                if self.active && session === self.video {
                    if !success { self.info("操作失败，请检查手机", .systemOrange) }
                    completion?(success)
                }
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if video == nil && audio == nil && !finalizing { return .terminateNow }
        quitting = true
        reconnect = false
        stopSession()
        return .terminateLater
    }
}

let app = NSApplication.shared
let delegate = Mirror()
app.setActivationPolicy(.regular)
app.delegate = delegate
app.run()
