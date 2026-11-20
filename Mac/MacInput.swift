import AppKit
import CoreGraphics
import IOKit.hidsystem

/// Converts a paired phone's input into Quartz events. All calls run on the main thread.
final class MacInput {
    private enum Hold { case drag, pencil }

    private let readCursor: () -> CGPoint
    private let post: (CGEvent) -> Void
    private let now: () -> TimeInterval
    private var mainDisplay: CGRect
    private var displays: [CGRect]
    private var hold: Hold?
    private var lastPoint: CGPoint?
    private var lastMove = -Double.infinity
    private var eventNumber: Int64 = 0
    private var scrollRemainder = CGPoint.zero

    init(mainDisplay: CGRect = CGDisplayBounds(CGMainDisplayID()), displays: [CGRect] = [],
         readCursor: @escaping () -> CGPoint = { CGEvent(source: nil)?.location ?? .zero },
         post: @escaping (CGEvent) -> Void = { $0.post(tap: .cghidEventTap) },
         now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.mainDisplay = mainDisplay
        self.displays = displays.isEmpty ? [mainDisplay] : displays
        self.readCursor = readCursor
        self.post = post
        self.now = now
    }

    var displayAspectRatio: Double { mainDisplay.width / max(mainDisplay.height, 1) }

    func updateDisplays() {
        releaseAll()
        mainDisplay = CGDisplayBounds(CGMainDisplayID())
        displays = NSScreen.screens.compactMap { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            return CGDisplayBounds(CGDirectDisplayID(number.uint32Value))
        }
        if displays.isEmpty { displays = [mainDisplay] }
    }

    // Within a burst, the WindowServer may not have applied the previous event yet.
    // Between gestures, start at the physical mouse's current location.
    private func currentPoint() -> CGPoint {
        if let lastPoint, hold != nil || now() - lastMove < 0.12 { return lastPoint }
        return readCursor()
    }

    private func bounded(_ point: CGPoint) -> CGPoint {
        var nearest = point
        var minDistance = Double.infinity
        for rect in displays {
            let candidate = CGPoint(x: min(max(point.x, rect.minX), max(rect.minX, rect.maxX - 1)),
                                    y: min(max(point.y, rect.minY), max(rect.minY, rect.maxY - 1)))
            let distance = hypot(point.x - candidate.x, point.y - candidate.y)
            if distance < minDistance {
                minDistance = distance
                nearest = candidate
            }
        }
        return nearest
    }

    private func pencilPoint(x: Double, y: Double) -> CGPoint? {
        guard x.isFinite, y.isFinite else { return nil }
        return CGPoint(x: mainDisplay.minX + min(max(x, 0), 1) * max(mainDisplay.width - 1, 0),
                       y: mainDisplay.minY + min(max(y, 0), 1) * max(mainDisplay.height - 1, 0))
    }

    private func mouse(_ type: CGEventType, at point: CGPoint, button: CGMouseButton = .left,
                       count: Int64 = 1, delta: CGPoint = .zero) {
        guard let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: button) else { return }
        event.setIntegerValueField(.mouseEventNumber, value: eventNumber)
        event.setIntegerValueField(.mouseEventClickState, value: count)
        event.setIntegerValueField(.mouseEventDeltaX, value: Int64(delta.x.rounded()))
        event.setIntegerValueField(.mouseEventDeltaY, value: Int64(delta.y.rounded()))
        post(event)
        lastPoint = point
        lastMove = now()
    }

    private func begin(_ newHold: Hold, at point: CGPoint) {
        endHold()
        eventNumber += 1
        mouse(.leftMouseDown, at: point)
        hold = newHold
    }

    private func endHold() {
        guard hold != nil else { return }
        mouse(.leftMouseUp, at: currentPoint())
        hold = nil
    }

    func releaseAll() {
        endHold()
        lastPoint = nil
        scrollRemainder = .zero
    }

    func handle(_ action: InputAction) {
        switch action {
        case let .move(dx, dy):
            guard hold != .pencil, dx.isFinite, dy.isFinite else { return }
            let start = currentPoint()
            let point = bounded(CGPoint(x: start.x + min(max(dx, -65_535), 65_535),
                                        y: start.y + min(max(dy, -65_535), 65_535)))
            mouse(hold == .drag ? .leftMouseDragged : .mouseMoved, at: point,
                  delta: CGPoint(x: point.x - start.x, y: point.y - start.y))
        case let .click(count):
            guard (1...2).contains(count) else { return }
            endHold()
            let point = currentPoint()
            eventNumber += 1
            mouse(.leftMouseDown, at: point, count: Int64(count))
            mouse(.leftMouseUp, at: point, count: Int64(count))
        case .rightClick:
            endHold()
            let point = currentPoint()
            eventNumber += 1
            mouse(.rightMouseDown, at: point, button: .right)
            mouse(.rightMouseUp, at: point, button: .right)
        case .dragBegin:
            if hold != .drag { begin(.drag, at: currentPoint()) }
        case .dragEnd:
            if hold == .drag { endHold() }
        case let .scroll(dx, dy):
            guard hold == nil, dx.isFinite, dy.isFinite else { return }
            let x = scrollRemainder.x + min(max(dx, -65_535), 65_535)
            let y = scrollRemainder.y + min(max(dy, -65_535), 65_535)
            let wheelX = Int32(x)
            let wheelY = Int32(y)
            scrollRemainder = CGPoint(x: x - Double(wheelX), y: y - Double(wheelY))
            if wheelX != 0 || wheelY != 0,
               let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: wheelY, wheel2: wheelX, wheel3: 0) {
                post(event)
            }
        case let .pencilDown(x, y):
            guard let point = pencilPoint(x: x, y: y) else { return }
            begin(.pencil, at: point)
        case let .pencilMove(x, y):
            guard hold == .pencil, let point = pencilPoint(x: x, y: y) else { return }
            let start = currentPoint()
            mouse(.leftMouseDragged, at: point, delta: CGPoint(x: point.x - start.x, y: point.y - start.y))
        case .pencilUp:
            if hold == .pencil { endHold() }
        case .releaseAll:
            releaseAll()
        }
    }

    func media(_ key: MediaKey) {
        let code: Int32
        switch key {
        case .playPause: code = NX_KEYTYPE_PLAY
        case .previous: code = NX_KEYTYPE_PREVIOUS
        case .next: code = NX_KEYTYPE_NEXT
        case .volumeDown: code = NX_KEYTYPE_SOUND_DOWN
        case .volumeUp: code = NX_KEYTYPE_SOUND_UP
        case .mute: code = NX_KEYTYPE_MUTE
        }

        // An auxiliary-control event encodes its key code in the high word and
        // its transition (NX_KEYDOWN / NX_KEYUP) in the next eight bits.
        for transition in [NX_KEYDOWN, NX_KEYUP] {
            let flags = UInt(transition) << 8
            let data = Int(code) << 16 | Int(flags)
            if let event = NSEvent.otherEvent(with: .systemDefined, location: .zero,
                                              modifierFlags: NSEvent.ModifierFlags(rawValue: flags),
                                              timestamp: now(), windowNumber: 0, context: nil,
                                              subtype: Int16(NX_SUBTYPE_AUX_CONTROL_BUTTONS),
                                              data1: data, data2: -1)?.cgEvent {
                post(event)
            }
        }
    }
}
