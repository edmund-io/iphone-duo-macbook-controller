import SwiftUI
import UIKit

@MainActor
final class ThumbWheelSession: ObservableObject {
    weak var view: ThumbWheelView?
    private(set) var padTouched = false

    func padContactsChanged(_ active: Bool) {
        padTouched = active
        if active { view?.cancel() }
    }

    func cancel() { view?.cancel() }
}

struct ThumbWheel: UIViewRepresentable {
    let session: ThumbWheelSession
    let send: (InputAction) -> Void

    func makeUIView(context: Context) -> ThumbWheelView { ThumbWheelView() }

    func updateUIView(_ view: ThumbWheelView, context: Context) {
        view.session = session
        session.view = view
        view.send = send
    }

    static func dismantleUIView(_ view: ThumbWheelView, coordinator: ()) { view.cancel() }
}

final class ThumbWheelView: UIView {
    weak var session: ThumbWheelSession?
    var send: (InputAction) -> Void = { _ in }
    private var finger: UITouch?
    private var motion = ThumbWheelMotion()
    private var link: CADisplayLink?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
        isAccessibilityElement = true
        accessibilityTraits = .adjustable
        accessibilityIdentifier = "Thumb wheel"
        accessibilityLabel = "Scroll wheel"
        accessibilityHint = "Swipe up to scroll farther down the page. Flick to coast. Touch to stop."
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) { (view: ThumbWheelView, _) in
            view.setNeedsDisplay()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: CGSize { CGSize(width: 44, height: 90) }

    override func draw(_ rect: CGRect) {
        let height = min(82, max(0, bounds.height - 8))
        let rail = CGRect(x: bounds.midX - 13, y: bounds.midY - height / 2, width: 26, height: height)
        (finger == nil ? UIColor.tertiarySystemFill : .secondarySystemFill).setFill()
        UIBezierPath(roundedRect: rail, cornerRadius: 13).fill()
        UIColor.secondaryLabel.withAlphaComponent(finger == nil ? 0.45 : 0.7).setStroke()
        let ridges = UIBezierPath()
        let count = min(3, max(0, Int((height - 18) / 14)))
        for i in -count...count {
            let y = rail.midY + CGFloat(i * 7)
            let width: CGFloat = abs(i) == count && count > 1 ? 8 : 12
            ridges.move(to: CGPoint(x: rail.midX - width / 2, y: y))
            ridges.addLine(to: CGPoint(x: rail.midX + width / 2, y: y))
        }
        ridges.lineWidth = 1.4
        ridges.lineCapStyle = .round
        ridges.stroke()
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard finger == nil, session?.padTouched == false,
              let touch = touches.first(where: { $0.type == .direct }) else { return }
        finger = touch
        emit(motion.begin(touch.location(in: self), at: touch.timestamp))
        stopLink()
        setNeedsDisplay()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let finger, touches.contains(finger) else { return }
        emit(motion.move(finger.location(in: self), at: finger.timestamp))
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let finger, touches.contains(finger) else { return }
        emit(motion.end(finger.location(in: self), at: finger.timestamp))
        self.finger = nil
        setNeedsDisplay()
        if motion.coasting {
            let link = CADisplayLink(target: self, selector: #selector(advance(_:)))
            self.link = link
            link.add(to: .main, forMode: .common)
        }
    }

    @objc private func advance(_ link: CADisplayLink) {
        emit(motion.tick(at: link.timestamp))
        if !motion.coasting { stopLink() }
    }

    private func stopLink() {
        link?.invalidate()
        link = nil
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { cancel() }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { cancel() }
    }

    func cancel() {
        stopLink()
        finger = nil
        emit(motion.finish(.cancelled))
        setNeedsDisplay()
    }

    private func emit(_ actions: [InputAction]) { actions.forEach(send) }

    private func accessibilityScroll(_ dy: Double) {
        guard session?.padTouched == false else { return }
        cancel()
        emit([.scroll(dx: 0, dy: dy, phase: .began), .scroll(dx: 0, dy: 0, phase: .ended)])
    }

    override func accessibilityIncrement() { accessibilityScroll(-110) }
    override func accessibilityDecrement() { accessibilityScroll(110) }
}
