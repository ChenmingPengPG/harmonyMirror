import AppKit

final class DirectInput: NSTextView {
    var onText: (String) -> Void = { _ in }
    var onKey: (String) -> Void = { _ in }
    private var pending = ""
    private var timer: Timer?
    private var composingKey = false

    // NSTextView's frame initializer calls this initializer to attach its text system.
    override init(frame: NSRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        isRichText = false
        backgroundColor = .controlBackgroundColor
        allowsUndo = false
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        isAutomaticTextReplacementEnabled = false
        textContainerInset = NSSize(width: 4, height: 6)
        self.textContainer?.maximumNumberOfLines = 1
        font = .systemFont(ofSize: 14)
    }

    required init?(coder: NSCoder) { fatalError("DirectInput 需通过代码创建") }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if string.isEmpty {
            let hint = "点手机输入框后直接打字或 ⌘V 粘贴，回车会发给手机"
            hint.draw(in: bounds.insetBy(dx: 10, dy: 6),
                      withAttributes: [.font: NSFont.systemFont(ofSize: 13),
                                       .foregroundColor: NSColor.placeholderTextColor])
        }
    }

    @objc func flush() {
        timer?.invalidate()
        timer = nil
        let text = pending
        pending = ""
        if !text.isEmpty { onText(text) }
    }

    func clearPending() {
        if hasMarkedText() {
            unmarkText()
            inputContext?.discardMarkedText()
        }
        string = ""
        pending = ""
        timer?.invalidate()
        timer = nil
    }

    override func unmarkText() {
        // NSTextView's default unmarkText calls insertText with the unfinished spelling.
        if hasMarkedText() { super.insertText("", replacementRange: markedRange()) }
    }

    override func keyDown(with event: NSEvent) {
        // Return may finish a candidate during this event. Never forward it twice.
        composingKey = hasMarkedText()
        defer { composingKey = false }
        super.keyDown(with: event)
    }

    override func insertText(_ value: Any, replacementRange: NSRange) {
        guard isEditable, let text = (value as? NSAttributedString)?.string ?? value as? String else { return }
        unmarkText()
        if !string.isEmpty { string = "" }
        pending += String(text.map { $0.isNewline || $0 == "\t" ? " " : $0 })
        if text.utf8.count != 1 || composingKey {
            flush()
        } else if timer == nil {
            timer = Timer.scheduledTimer(timeInterval: 0.06, target: self,
                                         selector: #selector(flush), userInfo: nil, repeats: false)
        }
    }

    override func paste(_ sender: Any?) { _ = readSelection(from: .general, type: .string) }
    override func pasteAsPlainText(_ sender: Any?) { paste(sender) }

    override func readSelection(from board: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard isEditable, !hasMarkedText(), type == .string, let text = board.string(forType: .string) else { return false }
        insertText(text, replacementRange: selectedRange())
        flush()
        return true
    }

    override func doCommand(by selector: Selector) {
        let key: String
        switch selector {
        case #selector(deleteBackward(_:)): key = "backspace"
        case #selector(insertNewline(_:)): key = "enter"
        case #selector(cancelOperation(_:)): key = "escape"
        default: super.doCommand(by: selector); return
        }
        guard isEditable else { return }
        if composingKey || hasMarkedText() {
            if key == "escape" { unmarkText() }
            return
        }
        flush()
        onKey(key)
    }
}
