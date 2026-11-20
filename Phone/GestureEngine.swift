import CoreGraphics
import Foundation

/// A committed gesture owns its contacts until the last lift.
struct GestureEngine {
    static let holdDuration: TimeInterval = 0.46
    private static let slop: CGFloat = 6
    private static let swipeDistance: CGFloat = 44
    private static let zoomStep: CGFloat = 1.20
    private enum Phase {
        case idle, oneFinger, moving, dragging, twoFingers, rightTapEnding
        case scrolling, pinching, swiping, ignored
    }

    let supportsNavigationGestures: Bool
    private var phase = Phase.idle
    private var contacts: [Int: CGPoint] = [:]
    private var origins: [Int: CGPoint] = [:]
    private var contactOrder: [Int] = []
    private var previousCenter = CGPoint.zero
    private var zoomReference: CGFloat = 0
    private var pendingPinchSpan: CGFloat?
    private var rightTapEligible = false
    private var started: TimeInterval = 0
    private var lastTap: (time: TimeInterval, point: CGPoint)?

    init(supportsNavigationGestures: Bool = true) {
        self.supportsNavigationGestures = supportsNavigationGestures
    }

    var isWaitingForHold: Bool { phase == .oneFinger }

    mutating func begin(_ new: [Int: CGPoint], at time: TimeInterval) -> [InputAction] {
        // Each begin event is newer than the existing fingers. IDs break ties
        // deterministically when UIKit delivers multiple new contacts together.
        let added = new.keys.filter { contacts[$0] == nil }.sorted()
        guard !added.isEmpty else { return [] }
        if contacts.isEmpty { started = time }
        for id in added { contacts[id] = new[id] }
        contactOrder.append(contentsOf: added)
        if contacts.count > 1 { lastTap = nil }
        if phase == .dragging { return [] }

        switch phase {
        case .idle, .oneFinger, .moving, .twoFingers, .swiping:
            rightTapEligible = contacts.count == 2 && phase != .moving
            switch contacts.count {
            case 1: phase = .oneFinger
            case 2: phase = !supportsNavigationGestures && phase == .moving ? .scrolling : .twoFingers
            case 3...4 where supportsNavigationGestures: phase = .swiping
            default: phase = .ignored
            }
            origins = contacts
            previousCenter = center
            zoomReference = span
            pendingPinchSpan = nil
        default:
            // Extra fingers cannot turn an existing scroll, pinch or completed
            // swipe into a second gesture before all of its fingers lift.
            phase = .ignored
        }
        return []
    }

    mutating func move(_ updates: [Int: CGPoint], ending: Bool = false) -> [InputAction] {
        let steering = contactOrder.last
        let oldSteeringPoint = steering.flatMap { contacts[$0] }
        for (id, point) in updates where contacts[id] != nil { contacts[id] = point }
        guard !contacts.isEmpty else { return [] }

        if phase == .dragging {
            guard let id = steering, let previous = oldSteeringPoint, let point = updates[id] else { return [] }
            return pointerMove(from: previous, to: point)
        }

        let current = center
        switch phase {
        case .oneFinger where passedTapSlop:
            phase = .moving
            lastTap = nil
        case .twoFingers:
            classifyTwoFingers(at: current, ending: ending)
        case .rightTapEnding where passedTapSlop:
            phase = .ignored
        case .swiping:
            return recognizeSwipe(at: current)
        default:
            break
        }

        switch phase {
        case .moving:
            defer { previousCenter = current }
            return pointerMove(from: previousCenter, to: current)
        case .scrolling:
            let dx = current.x - previousCenter.x
            let dy = current.y - previousCenter.y
            previousCenter = current
            return dx == 0 && dy == 0 ? [] : [.scroll(dx: dx, dy: dy)]
        case .pinching:
            return zoomSteps()
        default:
            return []
        }
    }

    mutating func hold(at time: TimeInterval) -> [InputAction] {
        guard phase == .oneFinger, time >= started + Self.holdDuration else { return [] }
        phase = .dragging
        lastTap = nil
        return [.dragBegin]
    }

    mutating func end(_ ended: [Int: CGPoint], at time: TimeInterval) -> [InputAction] {
        guard ended.keys.contains(where: { contacts[$0] != nil }) else { return [] }
        var actions = move(ended, ending: true)
        let point = center
        for id in ended.keys { contacts.removeValue(forKey: id) }
        contactOrder.removeAll { ended[$0] != nil }
        if !contacts.isEmpty {
            // In a drag, the newest surviving contact already has its own
            // up-to-date position. A handoff produces zero pointer movement.
            if phase != .dragging {
                phase = phase == .twoFingers && rightTapEligible ? .rightTapEnding : .ignored
            }
            return actions
        }

        switch phase {
        case .oneFinger where time - started < Self.holdDuration:
            let double = lastTap.map { time - $0.time <= 0.34 && Self.distance(point, $0.point) <= 24 } ?? false
            actions.append(.click(count: double ? 2 : 1))
            lastTap = double ? nil : (time, point)
        case .twoFingers, .rightTapEnding:
            if rightTapEligible && time - started <= 0.34 { actions.append(.rightClick) }
        case .dragging:
            actions.append(.dragEnd)
        default:
            break
        }
        phase = .idle
        origins.removeAll()
        return actions
    }

    mutating func cancel() -> [InputAction] {
        let active = !contacts.isEmpty
        self = GestureEngine(supportsNavigationGestures: supportsNavigationGestures)
        return active ? [.releaseAll] : []
    }

    private var passedTapSlop: Bool {
        contacts.contains { id, point in
            origins[id].map { Self.distance(point, $0) > Self.slop } ?? false
        }
    }

    private var center: CGPoint {
        guard !contacts.isEmpty else { return .zero }
        let sum = contacts.values.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.x, y: $0.y + $1.y) }
        return CGPoint(x: sum.x / CGFloat(contacts.count), y: sum.y / CGFloat(contacts.count))
    }

    private var span: CGFloat {
        guard contactOrder.count == 2, let a = contacts[contactOrder[0]], let b = contacts[contactOrder[1]] else { return 0 }
        // Almost coincident contacts must not turn sensor noise into zoom.
        return max(16, Self.distance(a, b))
    }

    private mutating func classifyTwoFingers(at current: CGPoint, ending: Bool) {
        guard passedTapSlop else {
            pendingPinchSpan = nil
            return
        }
        rightTapEligible = false
        guard supportsNavigationGestures else {
            phase = .scrolling
            return
        }

        let motion = contacts.map { id, point in
            let origin = origins[id] ?? point
            return CGVector(dx: point.x - origin.x, dy: point.y - origin.y)
        }
        let a = motion[0], b = motion[1]
        let bothMoved = min(hypot(a.dx, a.dy), hypot(b.dx, b.dy)) > 2
        let parallel = bothMoved && a.dx * b.dx + a.dy * b.dy > 0
        let translation = Self.distance(current, previousCenter)
        let distance = span
        let separation = abs(distance - zoomReference)
        if !parallel && separation >= 10 && separation > 1.4 * translation {
            // One sample from just one finger can also be the first half of
            // a parallel scroll. Allow an anchored pinch on continued motion.
            let continued = pendingPinchSpan.map { abs(distance - $0) >= 2 } ?? false
            if bothMoved || continued || ending { phase = .pinching }
            else if pendingPinchSpan == nil { pendingPinchSpan = distance }
        } else {
            pendingPinchSpan = nil
            if translation > Self.slop && (parallel || translation >= 0.7 * separation) { phase = .scrolling }
        }
    }

    private mutating func zoomSteps() -> [InputAction] {
        let distance = span
        var actions: [InputAction] = []
        while distance >= zoomReference * Self.zoomStep {
            zoomReference *= Self.zoomStep
            actions.append(.gesture(.zoomIn))
        }
        while distance <= zoomReference / Self.zoomStep {
            zoomReference /= Self.zoomStep
            actions.append(.gesture(.zoomOut))
        }
        return actions
    }

    private mutating func recognizeSwipe(at current: CGPoint) -> [InputAction] {
        let dx = current.x - previousCenter.x
        let dy = current.y - previousCenter.y
        let horizontal = abs(dx) > abs(dy)
        let primary = horizontal ? dx : dy
        let secondary = horizontal ? dy : dx
        guard abs(primary) >= Self.swipeDistance, abs(primary) >= 1.4 * abs(secondary) else { return [] }
        // A moving finger next to two resting fingers is not a three-finger swipe.
        let coordinated = contacts.allSatisfy { id, point in
            guard let origin = origins[id] else { return false }
            let motion = horizontal ? point.x - origin.x : point.y - origin.y
            return primary > 0 ? motion >= 12 : motion <= -12
        }
        guard coordinated else { return [] }
        phase = .ignored
        if contacts.count == 4 {
            return horizontal ? [.gesture(dx > 0 ? .back : .forward)] : []
        }
        if horizontal { return [.gesture(dx > 0 ? .spaceLeft : .spaceRight)] }
        return [.gesture(dy < 0 ? .missionControl : .appExpose)]
    }

    private func pointerMove(from previous: CGPoint, to point: CGPoint) -> [InputAction] {
        guard point != previous else { return [] }
        return [.move(dx: point.x - previous.x, dy: point.y - previous.y)]
    }

    private static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        hypot(a.x - b.x, a.y - b.y)
    }
}

/// Ink on the phone and absolute coordinates sent to the Mac use the same rectangle.
struct DrawingArea {
    let rect: CGRect

    init(bounds: CGRect, aspectRatio: Double) {
        guard bounds.width > 0, bounds.height > 0, aspectRatio.isFinite, aspectRatio > 0 else {
            rect = .zero
            return
        }
        let width = min(bounds.width, bounds.height * aspectRatio)
        let height = width / aspectRatio
        rect = CGRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2, width: width, height: height)
    }

    func normalized(_ point: CGPoint) -> (x: Double, y: Double)? {
        guard rect.width > 0, rect.height > 0 else { return nil }
        return (min(1, max(0, (point.x - rect.minX) / rect.width)),
                min(1, max(0, (point.y - rect.minY) / rect.height)))
    }
}
