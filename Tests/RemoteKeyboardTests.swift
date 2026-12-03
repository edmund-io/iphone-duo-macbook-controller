import UIKit

@main
@MainActor
struct RemoteKeyboardTests {
    static func main() {
        let view = RemoteKeyboardTextView(frame: .zero, textContainer: nil)
        let original = UUID(), replacement = UUID()
        var messages: [InputAction] = [], seenSessions: [UUID] = []
        var dismissed: UUID?
        func attach(_ id: UUID?) {
            view.configure(sessionID: id, send: { id, action in
                seenSessions.append(id)
                messages.append(action)
            }, dismiss: { dismissed = $0 })
        }
        func expect(_ expected: [InputAction], _ context: String) {
            precondition(messages == expected, "\(context): \(messages) != \(expected)")
            messages.removeAll()
        }

        attach(original)
        view.insertText("A")
        view.insertText("e\u{301}")
        view.insertText("👩🏽‍💻")
        view.insertText("\n")
        view.deleteBackward()
        view.deleteBackward()
        expect([.insertText("A"), .insertText("e\u{301}"), .insertText("👩🏽‍💻"),
                .editingKey(.returnKey), .editingKey(.backspace), .editingKey(.backspace)], "live keys")

        func mark(_ text: String) {
            view.setMarkedText(text, selectedRange: NSRange(location: text.utf16.count, length: 0))
        }
        mark("n")
        mark("ni")
        expect([], "Pinyin preedit")
        view.insertText("你")
        expect([.insertText("你")], "accept candidate by inserting")
        mark("hao")
        view.replace(view.markedTextRange!, withText: "好")
        view.unmarkText()
        expect([.insertText("好")], "replace a marked range and unmark")
        mark("日")
        view.unmarkText()
        expect([.insertText("日")], "accept marked text explicitly")
        mark("unfinished")
        view.setMarkedText(nil, selectedRange: NSRange(location: 0, length: 0))
        expect([], "IME cancels the preedit")
        mark("a")
        view.deleteBackward()
        expect([], "delete last local marked letter")
        view.deleteBackward()
        expect([.editingKey(.backspace)], "delete on Mac once local composition is empty")

        let start = view.endOfDocument
        view.replace(view.textRange(from: start, to: start)!, withText: "🪴")
        expect([.insertText("🪴")], "native range replacement")
        let beforeAnchor = view.beginningOfDocument
        view.replace(view.textRange(from: beforeAnchor, to: beforeAnchor)!, withText: "B")
        expect([.insertText("B")], "native insertion before local anchor")
        let words = "ភាសា\u{200B}ខ្មែរ"
        view.replace(view.textRange(from: view.beginningOfDocument, to: view.endOfDocument)!, withText: words)
        expect([.insertText(words)], "keep a word separator supplied by an input method")
        view.replace(view.textRange(from: view.beginningOfDocument, to: view.endOfDocument)!, withText: "")
        expect([.editingKey(.backspace)], "keyboards that delete by replacing a range")
        func buttons(in view: UIView) -> [UIButton] {
            view.subviews.flatMap { child in (child as? UIButton).map { [$0] } ?? buttons(in: child) }
        }
        let controls = buttons(in: view.inputAccessoryView!)
        for (label, key) in [("Tab", EditingKey.tab), ("Escape", .escape),
                             ("Left arrow", .left), ("Up arrow", .up), ("Down arrow", .down), ("Right arrow", .right)] {
            controls.first { $0.accessibilityLabel == label }!.sendActions(for: .primaryActionTriggered)
            expect([.editingKey(key)], "accessory " + label)
        }
        mark("cancel")
        controls.first { $0.accessibilityLabel == "Done" }!.sendActions(for: .primaryActionTriggered)
        view.unmarkText()
        expect([], "Done discards pending composition")
        precondition(dismissed == original)
        attach(replacement)
        view.insertText("Z")
        expect([.insertText("Z")], "new destination")
        precondition(seenSessions.dropLast().allSatisfy { $0 == original } && seenSessions.last == replacement)
        mark("stale")
        attach(nil)
        view.unmarkText()
        expect([], "disconnect discards pending composition")
        view.deactivate()
        print("Remote keyboard UIKit checks passed")
    }
}
