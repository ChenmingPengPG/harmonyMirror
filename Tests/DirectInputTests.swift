import AppKit

@main
struct DirectInputTests {
    @MainActor
    static func main() {
        _ = NSApplication.shared
        let view = DirectInput(frame: .zero)
        view.setFrameSize(NSSize(width: 360, height: 32))
        var text: [String] = []
        var keys: [String] = []
        view.onText = { text.append($0) }
        view.onKey = { keys.append($0) }
        let cursor = NSRange(location: NSNotFound, length: 0)
        func type(_ value: String) { view.insertText(value, replacementRange: cursor) }
        func mark() {
            view.setMarkedText("pin", selectedRange: NSRange(location: 3, length: 0), replacementRange: cursor)
        }
        func waitForBatch() { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.12)) }

        type("a")
        type("b")
        precondition(text.isEmpty, "英文连续按键应合批")
        waitForBatch()
        precondition(text == ["ab"] && view.string.isEmpty, "合批只发一次，不留本地副本")

        mark()
        precondition(view.hasMarkedText() && view.string == "pin", "输入法应显示组合文本")
        view.setMarkedText("pin1", selectedRange: NSRange(location: 4, length: 0), replacementRange: cursor)
        precondition(view.string == "pin1" && view.hasMarkedText(), "修改拼音仅应更新本地组合文本")
        view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        view.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
        view.flush()
        precondition(keys.isEmpty && text == ["ab"], "选词过程不能触发手机按键或泄露拼音")
        view.insertText(NSAttributedString(string: "拼"), replacementRange: view.markedRange())
        precondition(!view.hasMarkedText() && view.string.isEmpty && text == ["ab", "拼"], "只写入确认的候选")

        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("one\r\ntwo\t三", forType: .string)
        precondition(view.readSelection(from: board, type: .string))
        precondition(text.last == "one two 三" && keys.isEmpty, "粘贴应只写入单行纯文本，绝不按回车")

        type("x")
        view.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
        precondition(text.last == "x" && keys == ["backspace"], "退格前应先写入待发文字")
        view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        view.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        precondition(keys == ["backspace", "enter", "escape"], "不在选词时才应转发回车与返回")

        mark()
        precondition(!view.readSelection(from: board, type: .string), "候选尚未确认时不能混入粘贴内容")
        view.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        precondition(!view.hasMarkedText() && keys.count == 3, "选词时 Esc 只取消本地输入法")
        mark()
        view.unmarkText()
        precondition(!view.hasMarkedText() && text.count == 4, "结束输入法上下文时不能把拼音当成已确认文字")
        type("z")
        mark()
        view.clearPending()
        waitForBatch()
        precondition(text.count == 4 && view.string.isEmpty, "切换设备后不能补发先前的输入")
        print("通过直输合批、候选确认、纯文本粘贴、按键顺序及会话切换检查")
    }
}
