import SwiftUI
import UIKit

/// A persistent responder lets the keyboard keep focus when the pointer or Duo layout changes.
struct RemoteKeyboard: UIViewRepresentable {
    let sessionID: UUID?
    let send: (UUID, InputAction) -> Void
    let dismiss: (UUID) -> Void

    func makeUIView(context: Context) -> RemoteKeyboardTextView {
        RemoteKeyboardTextView(frame: .zero, textContainer: nil)
    }

    func updateUIView(_ view: RemoteKeyboardTextView, context: Context) {
        view.configure(sessionID: sessionID, send: send, dismiss: dismiss)
    }

    static func dismantleUIView(_ view: RemoteKeyboardTextView, coordinator: ()) {
        view.deactivate()
    }
}

final class RemoteKeyboardTextView: UITextView, UITextViewDelegate {
    // A local zero-width character gives iOS's delete/repeat key something to act on
    // even when all preceding letters have already been sent to the Mac.
    private static let anchor = "\u{200B}"
    private var sessionID: UUID?
    private var send: ((UUID, InputAction) -> Void)?
    private var dismiss: ((UUID) -> Void)?
    private var mutationDepth = 0
    private var resetting = false

    private lazy var bar = RemoteKeyboardBar(key: { [weak self] key in self?.press(key) },
                                             done: { [weak self] in self?.finish() })

    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        delegate = self
        backgroundColor = .clear
        textColor = .clear
        tintColor = .clear
        isScrollEnabled = false
        textContainerInset = .zero
        self.textContainer.lineFragmentPadding = 0
        accessibilityLabel = "Type on Mac"
        accessibilityIdentifier = "Mac keyboard input"
        autocorrectionType = .no
        spellCheckingType = .no
        autocapitalizationType = .none
        smartQuotesType = .no
        smartDashesType = .no
        smartInsertDeleteType = .no
        inlinePredictionType = .no
        writingToolsBehavior = .none
        inputAssistantItem.leadingBarButtonGroups = []
        inputAssistantItem.trailingBarButtonGroups = []
        inputAccessoryView = bar
        clearBuffer()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var undoManager: UndoManager? { nil }
    override var canBecomeFirstResponder: Bool { sessionID != nil && super.canBecomeFirstResponder }
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { false }

    func configure(sessionID: UUID?, send: @escaping (UUID, InputAction) -> Void, dismiss: @escaping (UUID) -> Void) {
        self.send = send
        self.dismiss = dismiss
        guard self.sessionID != sessionID else { return }
        deactivate()
        self.sessionID = sessionID
        if sessionID != nil && window != nil { becomeFirstResponder() }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil && sessionID != nil && !isFirstResponder { becomeFirstResponder() }
    }

    func deactivate() {
        // Resigning can make UIKit finalize a marked range. Invalidate its destination first.
        sessionID = nil
        if isFirstResponder { _ = resignFirstResponder() }
        clearBuffer()
    }

    override func resignFirstResponder() -> Bool {
        let ending = sessionID
        sessionID = nil
        let resigned = super.resignFirstResponder()
        if resigned {
            clearBuffer()
            if let ending { dismiss?(ending) }
        } else {
            sessionID = ending
        }
        return resigned
    }

    private func finish() {
        guard let id = sessionID else { return }
        deactivate()
        dismiss?(id)
    }

    private func press(_ key: EditingKey) {
        guard let id = sessionID else { return }
        if markedTextRange != nil { clearBuffer() }
        send?(id, .editingKey(key))
    }

    private func clearBuffer() {
        guard !resetting else { return }
        resetting = true
        if markedTextRange != nil { super.unmarkText() }
        text = Self.anchor
        selectedRange = NSRange(location: Self.anchor.utf16.count, length: 0)
        bar.composition = nil
        resetting = false
    }

    // UIKit can call its delegate, unmark, and replace during a single candidate selection.
    // Sample the native storage only after the outermost operation has completed.
    private func edit(_ change: () -> Void) {
        mutationDepth += 1
        change()
        mutationDepth -= 1
        flush()
    }

    override func setMarkedText(_ markedText: String?, selectedRange: NSRange) {
        edit { super.setMarkedText(markedText, selectedRange: selectedRange) }
    }

    override func unmarkText() { edit { super.unmarkText() } }

    override func replace(_ range: UITextRange, withText text: String) {
        edit { super.replace(range, withText: text) }
    }

    override func insertText(_ text: String) { edit { super.insertText(text) } }

    override func deleteBackward() {
        guard sessionID != nil else { return }
        if markedTextRange == nil && text == Self.anchor {
            press(.backspace)
        } else {
            edit { super.deleteBackward() }
        }
    }

    func textViewDidChange(_ textView: UITextView) { flush() }

    func textViewDidChangeSelection(_ textView: UITextView) {
        // Moving the iPhone keyboard's cursor must not put a later edit before the anchor.
        guard sessionID != nil, !resetting, mutationDepth == 0, markedTextRange == nil, text == Self.anchor else { return }
        let end = NSRange(location: Self.anchor.utf16.count, length: 0)
        if selectedRange != end { selectedRange = end }
    }

    private func flush() {
        guard let id = sessionID, !resetting, mutationDepth == 0 else { return }
        if let marked = markedTextRange {
            bar.composition = text(in: marked)
            return
        }
        let buffer = text ?? ""
        guard buffer != Self.anchor else {
            bar.composition = nil
            return
        }
        var committed = buffer
        if committed.hasPrefix(Self.anchor) {
            committed.removeFirst()
        } else if committed.hasSuffix(Self.anchor) {
            // UITextInput.replace can insert before the local anchor.
            committed.removeLast()
        }
        clearBuffer()
        if buffer.isEmpty {
            // Some keyboard paths delete by replacing the anchor's range directly.
            send?(id, .editingKey(.backspace))
        } else if committed == "\n" || committed == "\r" {
            send?(id, .editingKey(.returnKey))
        } else if committed == "\t" {
            send?(id, .editingKey(.tab))
        } else if !committed.isEmpty {
            send?(id, .insertText(committed))
        }
    }
}

private final class RemoteKeyboardBar: UIInputView {
    private let preview = UILabel()
    var composition: String? {
        get { preview.text }
        set {
            preview.text = newValue
            preview.accessibilityValue = newValue
            preview.isHidden = newValue?.isEmpty != false
        }
    }

    init(key: @escaping (EditingKey) -> Void, done: @escaping () -> Void) {
        super.init(frame: CGRect(x: 0, y: 0, width: 360, height: 44), inputViewStyle: .keyboard)
        autoresizingMask = [.flexibleWidth]
        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = false
        let keys = UIStackView()
        keys.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(keys)
        keys.addArrangedSubview(button(title: "Tab", label: "Tab") { key(.tab) })
        keys.addArrangedSubview(button(title: "Esc", label: "Escape") { key(.escape) })
        for (action, direction) in [(EditingKey.left, "left"), (.up, "up"), (.down, "down"), (.right, "right")] {
            keys.addArrangedSubview(button(symbol: "arrow." + direction, label: direction.capitalized + " arrow") {
                key(action)
            })
        }
        preview.font = .preferredFont(forTextStyle: .callout)
        preview.textColor = .secondaryLabel
        preview.isHidden = true
        preview.lineBreakMode = .byTruncatingHead
        preview.accessibilityLabel = "Composition"
        let dismiss = button(title: "Done", label: "Done") { done() }
        dismiss.setContentCompressionResistancePriority(.required, for: .horizontal)
        let row = UIStackView(arrangedSubviews: [scroll, preview, dismiss])
        row.spacing = 4
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 4),
            row.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -4),
            row.topAnchor.constraint(equalTo: topAnchor), row.bottomAnchor.constraint(equalTo: bottomAnchor),
            keys.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            keys.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            keys.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            keys.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            keys.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
            preview.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, multiplier: 0.35)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func button(title: String? = nil, symbol: String? = nil, label: String,
                        action: @escaping () -> Void) -> UIButton {
        var config = UIButton.Configuration.plain()
        config.title = title
        config.image = symbol.flatMap(UIImage.init(systemName:))
        config.baseForegroundColor = .label
        config.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 6, bottom: 0, trailing: 6)
        let button = UIButton(configuration: config, primaryAction: UIAction { _ in action() })
        button.accessibilityLabel = label
        button.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        return button
    }
}
