import SwiftUI
import UIKit

/// The control strip shares the pad's dot grid, but only the input view receives gestures.
struct TrackpadBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Canvas { context, size in
            let bounds = CGRect(origin: .zero, size: size)
            context.fill(Path(bounds), with: .color(Color(white: colorScheme == .dark ? 0.12 : 0.94)))
            let step: CGFloat = 24
            var dots = Path()
            for x in stride(from: bounds.midX.truncatingRemainder(dividingBy: step), to: bounds.maxX, by: step) {
                for y in stride(from: bounds.midY.truncatingRemainder(dividingBy: step), to: bounds.maxY, by: step) {
                    dots.addEllipse(in: CGRect(x: x, y: y, width: 1.5, height: 1.5))
                }
            }
            context.fill(dots, with: .color(.primary.opacity(0.12)))
        }
    }
}

struct TouchSurface: UIViewRepresentable {
    let enabled: Bool
    let haptics: Bool
    var supportsNavigationGestures = true
    var unfolded = false
    var onContactsChanged: (Bool) -> Void = { _ in }
    let send: (InputAction) -> Void

    func makeUIView(context: Context) -> PadView { PadView() }

    func updateUIView(_ view: PadView, context: Context) {
        view.configure(enabled: enabled, haptics: haptics, supportsNavigationGestures: supportsNavigationGestures,
                       unfolded: unfolded, onContactsChanged: onContactsChanged, send: send)
    }

    static func dismantleUIView(_ view: PadView, coordinator: ()) {
        view.cancelInput()
    }
}

final class PadView: UIView {
    private var enabled = false
    private var haptics = true
    private var send: (InputAction) -> Void = { _ in }
    private var gestures = GestureEngine()
    private var onContactsChanged: (Bool) -> Void = { _ in }
    private var unfolded = false
    private var pendingHold: DispatchWorkItem?
    private var previousSize: CGSize = .zero
    private let rings = ContactRings()
    private lazy var touchUpdates = UIUpdateLink(view: self)

    private lazy var feedback = UIImpactFeedbackGenerator(style: .light, view: self)

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        isOpaque = false
        backgroundColor = .clear
        layer.addSublayer(rings.layer)
        isAccessibilityElement = true
        accessibilityLabel = "Trackpad surface"
        accessibilityTraits = [.allowsDirectInteraction]
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: PadView, _) in
            view.rings.color = view.ringColor
        }
        rings.color = ringColor
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(enabled: Bool, haptics: Bool,
                   supportsNavigationGestures: Bool, unfolded: Bool,
                   onContactsChanged: @escaping (Bool) -> Void, send: @escaping (InputAction) -> Void) {
        if self.enabled != enabled || gestures.supportsNavigationGestures != supportsNavigationGestures || self.unfolded != unfolded {
            cancelInput()
            self.unfolded = unfolded
            gestures = GestureEngine(supportsNavigationGestures: supportsNavigationGestures)
        }
        self.onContactsChanged = onContactsChanged
        self.enabled = enabled
        self.haptics = haptics
        self.send = send
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if previousSize != bounds.size {
            cancelInput()
            previousSize = bounds.size
        }
        rings.layer.frame = bounds
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { cancelInput() }
    }

    private var ringColor: CGColor {
        UIColor.label.resolvedColor(with: traitCollection).withAlphaComponent(0.52).cgColor
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard enabled else { return }
        let points = fingerPoints(touches)
        guard !points.isEmpty else { return }
        if !gestures.hasContacts { onContactsChanged(true) }
        if !gestures.hasContacts, let screen = window?.windowScene?.screen {
            // The Duo's inner display has 430 native pixels per inch.
            let scale = unfolded ? 430 / (25.4 * screen.nativeScale) : nil
            if gestures.pointerPointsPerMillimeter != scale {
                gestures = GestureEngine(supportsNavigationGestures: gestures.supportsNavigationGestures,
                                         pointerPointsPerMillimeter: scale)
            }
            let maximum = Float(screen.maximumFramesPerSecond)
            touchUpdates.preferredFrameRateRange = CAFrameRateRange(minimum: min(60, maximum),
                                                                    maximum: maximum, preferred: maximum)
            touchUpdates.isEnabled = true
        }
        rings.begin(points)
        let timestamps = fingerValues(touches, \.timestamp)
        emit(gestures.begin(points, at: ProcessInfo.processInfo.systemUptime, timestamps: timestamps))
        pendingHold?.cancel()
        guard let deadline = gestures.holdDeadline else { return }
        let hold = DispatchWorkItem { [weak self] in
            guard let self, self.gestures.holdDeadline == deadline else { return }
            self.emit(self.gestures.hold(at: ProcessInfo.processInfo.systemUptime))
        }
        pendingHold = hold
        let remaining = max(0, deadline - ProcessInfo.processInfo.systemUptime)
        DispatchQueue.main.asyncAfter(deadline: .now() + remaining, execute: hold)
        if haptics { feedback.prepare() }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard enabled else { return }
        let points = fingerPoints(touches)
        rings.move(points)
        if !points.isEmpty { emit(gestures.move(points, timestamps: unfolded ? fingerValues(touches, \.timestamp) : [:])) }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard enabled else { return }
        let points = fingerPoints(touches)
        guard !points.isEmpty else { return }
        rings.end(points, reduceMotion: UIAccessibility.isReduceMotionEnabled)
        let timestamps = fingerValues(touches, \.timestamp)
        let wasTouched = gestures.hasContacts
        emit(gestures.end(points, at: ProcessInfo.processInfo.systemUptime, timestamps: timestamps))
        if wasTouched && !gestures.hasContacts { onContactsChanged(false) }
        if gestures.holdDeadline == nil { pendingHold?.cancel() }
        if !gestures.hasContacts { touchUpdates.isEnabled = false }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        let ids = Set(touches.lazy.filter { $0.type == .direct }.map { Int(bitPattern: ObjectIdentifier($0)) })
        let actions = gestures.cancelContacts(ids)
        guard !actions.isEmpty else { return }
        clearTouchTracking()
        if !gestures.hasContacts { onContactsChanged(false) }
        emit(actions)
    }

    func cancelInput() {
        if gestures.hasContacts { onContactsChanged(false) }
        clearTouchTracking()
        emit(gestures.cancel())
    }

    private func clearTouchTracking() {
        pendingHold?.cancel()
        pendingHold = nil
        touchUpdates.isEnabled = false
        rings.clear()
    }

    private func fingerPoints(_ touches: Set<UITouch>) -> [Int: CGPoint] {
        fingerValues(touches) { $0.preciseLocation(in: self) }
    }

    private func fingerValues<T>(_ touches: Set<UITouch>, _ value: (UITouch) -> T) -> [Int: T] {
        var values: [Int: T] = [:]
        for touch in touches where touch.type == .direct {
            values[Int(bitPattern: ObjectIdentifier(touch))] = value(touch)
        }
        return values
    }

    private func emit(_ actions: [InputAction]) {
        for action in actions {
            send(action)
            switch action {
            case .click, .rightClick, .dragBegin, .dragEnd:
                if haptics { feedback.impactOccurred() }
            default:
                break
            }
        }
    }
}

/// Each ring follows one direct touch. A lifted ring can finish fading while
/// UIKit reuses the object's address for a new finger.
private final class ContactRings {
    let layer = CALayer()
    private var active: [Int: CALayer] = [:]
    var color: CGColor? {
        didSet { layer.sublayers?.forEach { $0.borderColor = color } }
    }

    init() {
        layer.actions = ["bounds": NSNull(), "position": NSNull()]
    }

    func begin(_ points: [Int: CGPoint]) {
        for (id, point) in points where active[id] == nil {
            let ring = CALayer()
            ring.actions = ["position": NSNull(), "opacity": NSNull(), "borderColor": NSNull()]
            ring.bounds = CGRect(x: 0, y: 0, width: 40, height: 40)
            ring.cornerRadius = 20
            ring.borderWidth = 1.5
            ring.borderColor = color
            ring.position = point
            layer.addSublayer(ring)
            active[id] = ring
        }
    }

    func move(_ points: [Int: CGPoint]) {
        for (id, point) in points { active[id]?.position = point }
    }

    func end(_ points: [Int: CGPoint], reduceMotion: Bool) {
        for (id, point) in points {
            guard let ring = active.removeValue(forKey: id) else { continue }
            if reduceMotion {
                ring.removeFromSuperlayer()
            } else {
                ring.position = point
                CATransaction.begin()
                CATransaction.setCompletionBlock { ring.removeFromSuperlayer() }
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = 1
                fade.toValue = 0
                fade.duration = 0.12
                ring.opacity = 0
                ring.add(fade, forKey: "lift")
                CATransaction.commit()
            }
        }
    }

    func clear() {
        active.removeAll()
        layer.sublayers?.forEach { $0.removeFromSuperlayer() }
    }
}
