import AppKit
import ImageIO

final class Mirror: NSObject, NSApplicationDelegate, NSTextFieldDelegate {
    private var window: NSWindow!
    private let screen = PhoneView()
    private let status = NSTextField(labelWithString: "正在连接 USB 设备…")
    private let composer = NSTextField()
    private let writeButton = NSButton(title: "写入手机", target: nil, action: nil)
    private var stream = Process()
    private var lifetime = Pipe()
    private let controls = DispatchQueue(label: "phone.input")
    private var serial = ""
    private var active = false
    private var writing = false

    func applicationDidFinishLaunching(_ note: Notification) {
        // HDC uses the macOS per-user temporary directory on each invocation.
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
        let h = min(700, available.height - 172, (available.width - 90) * 0.70)
        let size = NSRect(x: 0, y: 0, width: round(h / 0.701), height: h+108)
        window = NSWindow(contentRect: size, styleMask: [.resizable,.titled,.closable,.miniaturizable],
                          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "鸿蒙投屏"
        window.minSize = NSSize(width: 460, height: 390)
        window.center()
        let content = window.contentView!
        func button(_ title: String, _ icon: String, _ action: Selector) -> NSButton {
            let b = NSButton(title: title, target: self, action: action)
            b.image = NSImage(systemSymbolName: icon, accessibilityDescription: title)
            b.imagePosition = .imageLeading
            b.imageHugsTitle = true
            b.bezelStyle = .rounded
            b.setContentHuggingPriority(.required, for: .horizontal)
            return b
        }
        let back = button("返回", "chevron.left", #selector(goBack))
        back.keyEquivalent = "\u{1b}"
        let home = button("桌面", "house", #selector(goHome))
        let delete = button("退格", "delete.left", #selector(backspace))
        let enter = button("回车", "return", #selector(enterKey))
        enter.toolTip = "模拟手机回车键，部分应用会直接发送消息"
        status.font = .systemFont(ofSize: 12, weight: .medium)
        status.textColor = .secondaryLabelColor
        status.alignment = .center
        status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        status.setContentHuggingPriority(.defaultLow, for: .horizontal)
        composer.placeholderString = "先点手机输入框，在这里输入或粘贴，按回车写入。请勿输入密码或验证码"
        composer.toolTip = "写入时会使用手机剪贴板。敏感信息请直接在手机上输入。"
        composer.bezelStyle = .roundedBezel
        composer.controlSize = .large
        composer.usesSingleLineMode = true
        composer.font = .systemFont(ofSize: 14)
        composer.delegate = self
        composer.target = self
        composer.action = #selector(writeText)
        composer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        composer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        writeButton.controlSize = .large
        writeButton.bezelStyle = .rounded
        writeButton.bezelColor = .controlAccentColor
        writeButton.target = self
        writeButton.action = #selector(writeText)
        writeButton.setContentHuggingPriority(.required, for: .horizontal)
        let top = NSStackView()
        top.setViews([back, home], in: .leading)
        top.setViews([status], in: .center)
        top.setViews([delete, enter], in: .trailing)
        let bottom = NSStackView(views: [composer, writeButton])
        for view in [top, screen, bottom] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        for row in [top, bottom] {
            row.spacing = 8
            row.detachesHiddenViews = false
            row.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14).isActive = true
            row.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14).isActive = true
        }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: content.topAnchor),
            top.heightAnchor.constraint(equalToConstant: 48),
            screen.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            screen.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            screen.topAnchor.constraint(equalTo: top.bottomAnchor),
            screen.bottomAnchor.constraint(equalTo: bottom.topAnchor),
            bottom.heightAnchor.constraint(equalToConstant: 60),
            bottom.bottomAnchor.constraint(equalTo: content.bottomAnchor)
        ])
        screen.focusComposer = { [weak self] in
            guard let self = self, self.composer.currentEditor() == nil else { return }
            self.window.makeFirstResponder(self.composer)
        }
        screen.performInput = { [weak self] cmd in self?.send(cmd) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        streamFrames()
    }

    private func streamFrames() {
        let frames = Pipe(), errors = Pipe()
        stream = Process()
        lifetime = Pipe()
        stream.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        stream.arguments = ["-IB", Bundle.main.path(forResource: "bridge", ofType: "py")!]
        stream.standardInput = lifetime
        stream.standardOutput = frames
        stream.standardError = errors
        do { try stream.run() }
        catch { unavailable("无法启动 Python 3，请重新运行安装脚本。"); return }
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let input = frames.fileHandleForReading
            var line = Data()
            while line.count < 256 {
                let part = input.readData(ofLength: 1)
                if part.isEmpty || part.first == 10 { break }
                line.append(part)
            }
            let device = String(decoding: line, as: UTF8.self)
            while !device.isEmpty {
                let header = input.readData(ofLength: 4)
                guard header.count == 4 else { break }
                let size = header.reduce(0) { $0 * 256 + Int($1) }
                guard (1...32_000_000).contains(size) else { break }
                let bytes = input.readData(ofLength: size)
                guard bytes.count == size else { break }
                guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
                      let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { continue }
                DispatchQueue.main.sync {
                    self.screen.frameImage = image
                    if !self.active {
                        self.serial = device
                        self.active = true
                        self.showConnected()
                    }
                }
            }
            input.closeFile()
            self.lifetime.fileHandleForWriting.closeFile()
            let problem = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            DispatchQueue.main.async {
                self.unavailable(problem.isEmpty ? "USB 连接已断开，请重新连接并打开应用。" : problem)
            }
        }
    }

    private func unavailable(_ message: String) {
        active = false
        screen.frameImage = nil
        status.stringValue = "未连接"
        let alert = NSAlert()
        alert.messageText = "无法继续投屏"
        alert.informativeText = message
        alert.addButton(withTitle: "重新连接")
        alert.addButton(withTitle: "退出")
        alert.beginSheetModal(for: window) { response in
            if response == .alertFirstButtonReturn {
                self.status.stringValue = "正在连接 USB 设备…"
                self.status.textColor = .secondaryLabelColor
                self.writing = false
                self.writeButton.isEnabled = true
                self.streamFrames()
            } else { NSApp.terminate(nil) }
        }
    }

    private func showConnected() {
        status.stringValue = "USB 已连接"
        status.textColor = .systemGreen
    }

    @objc private func goBack() { send("uitest uiInput keyEvent Back") }
    @objc private func goHome() { send("uitest uiInput keyEvent Home") }
    @objc private func backspace() { send("uitest uiInput keyEvent 2055") }
    @objc private func enterKey() { send("uitest uiInput keyEvent 2054") }
    @objc private func writeText() {
        let text = composer.stringValue
        guard !writing, active, !text.isEmpty else { return }
        // Transport as a single quoted argument even for quotes, spaces and shell symbols.
        let encoded = Data(text.utf8).base64EncodedString()
        writing = true
        writeButton.isEnabled = false
        send("uitest uiInput text \"$(echo \(encoded) | base64 -d)\"") { [weak self] success in
            guard let self = self else { return }
            self.writing = false
            self.writeButton.isEnabled = true
            if success && self.composer.stringValue == text { self.composer.stringValue = "" }
            self.window.makeFirstResponder(self.composer)
        }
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
        guard active else { NSSound.beep(); return }
        let device = serial
        let session = stream
        controls.async {
            guard session.isRunning else { return }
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
                if self.active && session === self.stream {
                    if success { self.showConnected() }
                    else {
                        self.status.stringValue = "操作失败，请检查手机"
                        self.status.textColor = .systemOrange
                    }
                    completion?(success)
                }
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ note: Notification) {
        lifetime.fileHandleForWriting.closeFile()
    }
}

let app = NSApplication.shared
let delegate = Mirror()
app.setActivationPolicy(.regular)
app.delegate = delegate
app.run()
