import SwiftUI
import UIKit

enum PadMode: String, CaseIterable {
    case trackpad = "Trackpad"
    case pencil = "Pencil"
}

struct TouchSurface: UIViewRepresentable {
    let mode: PadMode
    let enabled: Bool
    let aspectRatio: Double
    let haptics: Bool
    let send: (InputAction) -> Void

    func makeUIView(context: Context) -> PadView { PadView() }

    func updateUIView(_ view: PadView, context: Context) {
        view.configure(mode: mode, enabled: enabled, aspectRatio: aspectRatio, haptics: haptics, send: send)
    }

    static func dismantleUIView(_ view: PadView, coordinator: ()) {
        view.cancelInput()
    }
}

final class PadView: UIView {
    private var mode = PadMode.trackpad
    private var enabled = false
    private var aspectRatio: Double = 1.6
    private var haptics = true
    private var send: (InputAction) -> Void = { _ in }
    private var gestures = GestureEngine()
    private var holdTimer: Timer?
    private var previousSize: CGSize = .zero

    private var pencil: UITouch?
    private var lastPencilPoint: CGPoint?
    private let inkLayer = CAShapeLayer()
    private var inkPath: UIBezierPath?
    private lazy var feedback = UIImpactFeedbackGenerator(style: .light, view: self)

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        isOpaque = true
        contentMode = .redraw
        inkLayer.fillColor = nil
        inkLayer.strokeColor = UIColor(red: 0.10, green: 0.55, blue: 0.43, alpha: 1).cgColor
        inkLayer.lineWidth = 2
        inkLayer.lineCap = .round
        inkLayer.lineJoin = .round
        layer.addSublayer(inkLayer)
        isAccessibilityElement = true
        accessibilityTraits = [.allowsDirectInteraction]
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: PadView, _) in
            view.setNeedsDisplay()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(mode: PadMode, enabled: Bool, aspectRatio: Double, haptics: Bool, send: @escaping (InputAction) -> Void) {
        if self.mode != mode || self.enabled != enabled || self.aspectRatio != aspectRatio {
            cancelInput()
            setNeedsDisplay()
        }
        self.mode = mode
        self.enabled = enabled
        self.aspectRatio = aspectRatio
        self.haptics = haptics
        self.send = send
        accessibilityLabel = mode == .trackpad ? "Trackpad surface" : "Apple Pencil surface"
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if previousSize != bounds.size {
            cancelInput()
            previousSize = bounds.size
        }
        inkLayer.frame = bounds
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { cancelInput() }
    }

    private var drawingArea: DrawingArea {
        DrawingArea(bounds: bounds.insetBy(dx: 4, dy: 4), aspectRatio: aspectRatio)
    }

    override func draw(_ rect: CGRect) {
        guard let graphics = UIGraphicsGetCurrentContext() else { return }
        UIColor.secondarySystemBackground.setFill()
        graphics.fill(bounds)
        let isDrawing = mode == .pencil
        let surface = isDrawing ? drawingArea.rect : bounds
        let dark = traitCollection.userInterfaceStyle == .dark
        let surfaceColor = isDrawing ? UIColor.systemBackground : UIColor(white: dark ? 0.12 : 0.94, alpha: 1)
        surfaceColor.setFill()
        graphics.fill(surface)
        if isDrawing {
            graphics.setStrokeColor(UIColor.separator.cgColor)
            graphics.setLineWidth(1 / max(traitCollection.displayScale, 1))
            graphics.stroke(surface)
        } else {
            UIColor.label.withAlphaComponent(0.12).setFill()
            let step: CGFloat = 24
            for x in stride(from: bounds.midX.truncatingRemainder(dividingBy: step), to: bounds.maxX, by: step) {
                for y in stride(from: bounds.midY.truncatingRemainder(dividingBy: step), to: bounds.maxY, by: step) {
                    graphics.fillEllipse(in: CGRect(x: x, y: y, width: 1.5, height: 1.5))
                }
            }
        }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard enabled else { return }
        if mode == .pencil {
            guard pencil == nil, let touch = touches.first(where: { $0.type == .pencil }) else { return }
            let point = touch.preciseLocation(in: self)
            guard drawingArea.rect.contains(point), let unit = drawingArea.normalized(point) else { return }
            pencil = touch
            lastPencilPoint = point
            let path = UIBezierPath()
            path.move(to: point)
            inkPath = path
            send(.pencilDown(x: unit.x, y: unit.y))
        } else {
            let points = fingerPoints(touches)
            guard !points.isEmpty else { return }
            let now = ProcessInfo.processInfo.systemUptime
            emit(gestures.begin(points, at: now))
            holdTimer?.invalidate()
            // A hold is recognized only while exactly one stationary contact remains.
            let timer = Timer(fire: Date(timeIntervalSinceNow: GestureEngine.holdDuration), interval: 0, repeats: false) { [weak self] _ in
                guard let self else { return }
                let actions = self.gestures.hold(at: max(now + GestureEngine.holdDuration, ProcessInfo.processInfo.systemUptime))
                self.emit(actions)
            }
            holdTimer = timer
            RunLoop.main.add(timer, forMode: .common)
            if haptics { feedback.prepare() }
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard enabled else { return }
        if mode == .pencil {
            if let pencil, touches.contains(pencil) { movePencil(pencil, event: event) }
        } else {
            let points = fingerPoints(touches)
            if !points.isEmpty { emit(gestures.move(points)) }
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard enabled else { return }
        if mode == .pencil {
            if let pencil, touches.contains(pencil) {
                movePencil(pencil, event: event)
                send(.pencilUp)
                clearInk()
            }
        } else {
            let points = fingerPoints(touches)
            guard !points.isEmpty else { return }
            holdTimer?.invalidate()
            emit(gestures.end(points, at: ProcessInfo.processInfo.systemUptime))
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        if mode == .pencil, let pencil, !touches.contains(pencil) { return }
        cancelInput()
    }

    func cancelInput() {
        holdTimer?.invalidate()
        holdTimer = nil
        if pencil != nil { send(.pencilUp) }
        clearInk()
        emit(gestures.cancel())
    }

    private func clearInk() {
        pencil = nil
        lastPencilPoint = nil
        inkPath = nil
        inkLayer.path = nil
    }

    private func movePencil(_ pencil: UITouch, event: UIEvent?) {
        let area = drawingArea
        for sample in event?.coalescedTouches(for: pencil) ?? [pencil] {
            let raw = sample.preciseLocation(in: self)
            guard let unit = area.normalized(raw) else { continue }
            let point = CGPoint(x: area.rect.minX + unit.x * area.rect.width, y: area.rect.minY + unit.y * area.rect.height)
            guard point != lastPencilPoint else { continue }
            inkPath?.addLine(to: point)
            lastPencilPoint = point
            send(.pencilMove(x: unit.x, y: unit.y))
        }
        inkLayer.path = inkPath?.cgPath
    }

    private func fingerPoints(_ touches: Set<UITouch>) -> [Int: CGPoint] {
        var locations: [Int: CGPoint] = [:]
        for touch in touches where touch.type == .direct {
            locations[Int(bitPattern: ObjectIdentifier(touch))] = touch.location(in: self)
        }
        return locations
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
