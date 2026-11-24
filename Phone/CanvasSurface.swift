import Combine
import SwiftUI
import UIKit

struct CanvasSurface: UIViewRepresentable {
    let frames: CurrentValueSubject<CanvasVideoFrame?, Never>
    let enabled: Bool
    let fitRequest: Int
    let interruption: UInt64
    let send: (InputAction) -> Void
    let decodeFailed: () -> Void

    func makeUIView(context: Context) -> WindowDrawingView { WindowDrawingView() }

    func updateUIView(_ view: WindowDrawingView, context: Context) {
        view.configure(frames: frames, enabled: enabled, fitRequest: fitRequest, interruption: interruption,
                       send: send, decodeFailed: decodeFailed)
    }

    static func dismantleUIView(_ view: WindowDrawingView, coordinator: ()) { view.detach() }
}

final class WindowDrawingView: UIView {
    private let picture = CALayer()
    private let ink = CAShapeLayer()
    private let decoder = CanvasDecoder()
    private let decodeQueue = DispatchQueue(label: "io.edmund.iphone-duo-macbook-controller.canvas.decode", qos: .userInitiated)
    private weak var source: CurrentValueSubject<CanvasVideoFrame?, Never>?
    private var subscription: AnyCancellable?
    private var decodeGeneration = 0
    private var decoding = false
    private var latest: CanvasVideoFrame?
    private var incomingRevision: UInt64?
    private var revision: UInt64?
    private var drawableRevision: UInt64?
    private var viewport = CanvasViewport()
    private var send: (InputAction) -> Void = { _ in }
    private var decodeFailed: () -> Void = {}
    private var inputEnabled = false
    private var fitRequest = 0
    private var interruption: UInt64 = 0
    private var pencil: UITouch?
    private var previousPoint: CGPoint?
    private var path = UIBezierPath()
    private var inkExpiry: DispatchWorkItem?
    private var fingers: [ObjectIdentifier: CGPoint] = [:]

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .secondarySystemBackground
        clipsToBounds = true
        isMultipleTouchEnabled = true
        isAccessibilityElement = true
        accessibilityLabel = "Shared Mac window"
        accessibilityHint = "Draw with Apple Pencil. Pinch or pan with two fingers."
        accessibilityTraits = .allowsDirectInteraction
        picture.actions = ["contents": NSNull(), "position": NSNull(), "bounds": NSNull()]
        layer.addSublayer(picture)
        ink.actions = ["path": NSNull(), "position": NSNull(), "bounds": NSNull()]
        ink.lineWidth = 2
        ink.lineCap = .round
        ink.lineJoin = .round
        ink.fillColor = nil
        ink.strokeColor = UIColor.systemTeal.withAlphaComponent(0.75).cgColor
        layer.addSublayer(ink)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(frames: CurrentValueSubject<CanvasVideoFrame?, Never>, enabled: Bool, fitRequest: Int,
                   interruption: UInt64, send: @escaping (InputAction) -> Void, decodeFailed: @escaping () -> Void) {
        self.send = send
        self.decodeFailed = decodeFailed
        if inputEnabled != enabled || self.interruption != interruption || self.fitRequest != fitRequest {
            cancelInput()
        }
        if self.fitRequest != fitRequest { fit(size: viewport.imageSize) }
        self.fitRequest = fitRequest
        self.interruption = interruption
        inputEnabled = enabled
        if source !== frames {
            subscription?.cancel()
            clearFrame()
            source = frames
            subscription = frames.sink { [weak self] frame in self?.receive(frame) }
        }
    }

    func detach() {
        subscription?.cancel()
        subscription = nil
        source = nil
        clearFrame()
    }

    private func clearFrame() {
        cancelInput()
        decodeGeneration &+= 1
        latest = nil
        incomingRevision = nil
        revision = nil
        drawableRevision = nil
        picture.contents = nil
        fit(size: .zero)
    }

    private func receive(_ frame: CanvasVideoFrame?) {
        guard let frame else { clearFrame(); return }
        if let incomingRevision, incomingRevision != frame.revision {
            // The receiver has invalidated the old target. Wait for the replacement picture.
            clearFrame()
        }
        incomingRevision = frame.revision
        if decoding { latest = frame; return }
        decode(frame)
    }

    private func decode(_ frame: CanvasVideoFrame) {
        decoding = true
        let generation = decodeGeneration
        decodeQueue.async { [weak self, decoder] in
            let image = decoder.image(for: frame)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.decoding = false
                if generation == self.decodeGeneration {
                    if let image {
                        self.present(image, revision: frame.revision)
                    } else {
                        self.clearFrame()
                        self.decodeFailed()
                    }
                }
                if let next = self.latest {
                    self.latest = nil
                    self.decode(next)
                }
            }
        }
    }

    private func present(_ image: CGImage, revision: UInt64) {
        let size = CGSize(width: image.width, height: image.height)
        let newGeometry = self.revision != revision || size != viewport.imageSize
        if newGeometry {
            cancelInput()
            drawableRevision = nil
            let generation = decodeGeneration
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            CATransaction.setCompletionBlock { [weak self] in
                guard let self, self.decodeGeneration == generation, self.revision == revision else { return }
                // A new window position becomes drawable only after its picture has been committed.
                self.drawableRevision = revision
            }
            fit(size: size)
        }
        self.revision = revision
        picture.contents = image
        if newGeometry { CATransaction.commit() }
        // The Mac supplies the finished brush shape. Keep a short local trail between frames.
        if let previousPoint { startInk(at: previousPoint) }
        else { clearInk() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        ink.frame = bounds
        if bounds != viewport.bounds {
            cancelInput()
            fit(size: viewport.imageSize)
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { cancelInput() }
    }

    private func fit(size: CGSize) {
        viewport.fit(bounds: bounds, imageSize: size)
        picture.frame = viewport.imageRect
    }

    private func startInk(at point: CGPoint) {
        inkExpiry?.cancel()
        path = UIBezierPath()
        path.move(to: CGPoint(x: point.x - 0.05, y: point.y))
        path.addLine(to: point)
        ink.path = path.cgPath
    }

    private func clearInk() {
        inkExpiry?.cancel()
        inkExpiry = nil
        path = UIBezierPath()
        ink.path = nil
    }

    private func cancelInput() {
        if pencil != nil { send(.pencilUp) }
        pencil = nil
        previousPoint = nil
        fingers.removeAll()
        clearInk()
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard inputEnabled, let revision = drawableRevision else { return }
        if let touch = touches.first(where: { $0.type == .pencil }), pencil == nil {
            let point = touch.preciseLocation(in: self)
            guard let unit = viewport.normalized(point) else { return }
            fingers.removeAll()
            pencil = touch
            previousPoint = point
            startInk(at: point)
            send(.windowPencilDown(revision: revision, x: unit.x, y: unit.y))
        } else if pencil == nil {
            updateFingers(touches, added: true)
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard inputEnabled else { return }
        if let pencil {
            if touches.contains(pencil) { move(pencil, event: event) }
        } else {
            updateFingers(touches, added: false)
        }
    }

    private func move(_ touch: UITouch, event: UIEvent?) {
        guard let revision = drawableRevision else { return }
        for sample in event?.coalescedTouches(for: touch) ?? [touch] {
            let point = sample.preciseLocation(in: self)
            guard let unit = viewport.normalized(point) else { cancelInput(); return }
            guard previousPoint != point else { continue }
            previousPoint = point
            path.addLine(to: point)
            send(.windowPencilMove(revision: revision, x: unit.x, y: unit.y))
        }
        ink.path = path.cgPath
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let pencil, touches.contains(pencil) {
            move(pencil, event: event)
            if self.pencil != nil {
                send(.pencilUp)
                self.pencil = nil
                previousPoint = nil
                // A tap on a static Mac window may produce no new video frame.
                let expiry = DispatchWorkItem { [weak self] in self?.clearInk() }
                inkExpiry = expiry
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: expiry)
            }
        }
        for touch in touches { fingers.removeValue(forKey: ObjectIdentifier(touch)) }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let pencil, touches.contains(pencil) { cancelInput() }
        for touch in touches { fingers.removeValue(forKey: ObjectIdentifier(touch)) }
    }

    private func updateFingers(_ touches: Set<UITouch>, added: Bool) {
        let old = fingers
        for touch in touches where touch.type == .direct {
            let id = ObjectIdentifier(touch)
            if added || fingers[id] != nil { fingers[id] = touch.preciseLocation(in: self) }
        }
        guard !added, old.count == 2, fingers.count == 2 else { return }
        let ids = Array(old.keys)
        guard let a = old[ids[0]], let b = old[ids[1]], let newA = fingers[ids[0]], let newB = fingers[ids[1]] else { return }
        let oldSpan = hypot(a.x - b.x, a.y - b.y)
        guard oldSpan > 1 else { return }
        let oldCenter = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        let newCenter = CGPoint(x: (newA.x + newB.x) / 2, y: (newA.y + newB.y) / 2)
        viewport.navigate(from: oldCenter, to: newCenter, scale: hypot(newA.x - newB.x, newA.y - newB.y) / oldSpan)
        clearInk()
        picture.frame = viewport.imageRect
    }
}
