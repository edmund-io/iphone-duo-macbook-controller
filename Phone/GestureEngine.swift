import CoreGraphics
import Foundation

/// A committed gesture owns its contacts until the last lift.
struct GestureEngine {
    static let holdDuration: TimeInterval = 0.46
    private static let motionThreshold: CGFloat = 2
    private static let tapAllowance: CGFloat = 6
    // Allow a staggered landing, but require overlapping contact beyond a brief brush.
    private static let maximumLandingSkew: TimeInterval = 0.080
    private static let minimumOverlap: TimeInterval = 0.020
    private static let swipeDistance: CGFloat = 44
    private static let zoomStep: CGFloat = 1.20
    private static let zoomTrigger: CGFloat = 1.12
    private enum Phase {
        case idle, oneFinger, moving, dragging, twoFingers, rightTapEnding
        case scrolling, pinching, swiping, ignored
    }

    private struct TapContact {
        let origin: CGPoint
        let down: TimeInterval
        var up: TimeInterval?
    }

    let supportsNavigationGestures: Bool
    // A nil physical scale keeps the original folded one-point mapping.
    let pointerPointsPerMillimeter: CGFloat?
    private var pointerResponse = UnfoldedPointerResponse()
    private var phase = Phase.idle
    private var contacts: [Int: CGPoint] = [:]
    private var origins: [Int: CGPoint] = [:]
    private var contactOrder: [Int] = []
    private var previousCenter = CGPoint.zero
    private var zoomReference: CGFloat = 0
    private var pendingPinchSpan: CGFloat?
    private var scrollStarted = false
    // Keep tap origins across finger arrivals. Scroll and pinch origins deliberately
    // restart when the number of fingers changes.
    private var tapContacts: [Int: TapContact] = [:]
    private var lastTap: (time: TimeInterval, point: CGPoint)?

    init(supportsNavigationGestures: Bool = true, pointerPointsPerMillimeter: CGFloat? = nil) {
        self.supportsNavigationGestures = supportsNavigationGestures
        self.pointerPointsPerMillimeter = pointerPointsPerMillimeter
    }

    var holdDeadline: TimeInterval? {
        guard phase == .oneFinger, let contact = tapContacts.values.first else { return nil }
        return contact.down + Self.holdDuration
    }
    var hasContacts: Bool { !contacts.isEmpty }

    mutating func begin(_ new: [Int: CGPoint], at time: TimeInterval,
                        timestamps: [Int: TimeInterval] = [:]) -> [InputAction] {
        // Each begin event is newer than the existing fingers. IDs break ties
        // deterministically when UIKit delivers multiple new contacts together.
        let added = new.keys.filter { contacts[$0] == nil }.sorted()
        guard !added.isEmpty else { return [] }
        let canTap = (phase == .idle || phase == .oneFinger) && contacts.count + added.count <= 2
        if !canTap { tapContacts.removeAll(keepingCapacity: true) }
        for id in added {
            guard let point = new[id] else { continue }
            contacts[id] = point
            if canTap { tapContacts[id] = TapContact(origin: point, down: timestamps[id] ?? time) }
        }
        if let newest = added.last {
            pointerResponse.reset(at: timestamps[newest] ?? time)
        }
        contactOrder.append(contentsOf: added)
        if contacts.count > 1 { lastTap = nil }
        if phase == .dragging { return [] }

        switch phase {
        case .idle, .oneFinger, .moving, .twoFingers, .swiping:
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
            return finishScroll(.cancelled)
        }
        return []
    }

    mutating func move(_ updates: [Int: CGPoint], ending: Bool = false,
                       timestamps: [Int: TimeInterval] = [:]) -> [InputAction] {
        let steering = contactOrder.last
        let oldSteeringPoint = steering.flatMap { contacts[$0] }
        for (id, point) in updates where contacts[id] != nil {
            contacts[id] = point
            if let tap = tapContacts[id], Self.distance(tap.origin, point) > Self.tapAllowance {
                tapContacts.removeAll(keepingCapacity: true)
            }
        }
        guard !contacts.isEmpty else { return [] }

        if phase == .dragging {
            guard let id = steering, let previous = oldSteeringPoint, let point = updates[id] else { return [] }
            return pointerMove(from: previous, to: point, at: timestamps[id])
        }

        let current = center
        switch phase {
        case .oneFinger:
            // Under the tap allowance, confirm a second sample moving in the
            // same direction. A single shift as a finger settles can still tap.
            let travel = Self.distance(current, previousCenter)
            let previous = oldSteeringPoint ?? previousCenter
            let progression = (previous.x - previousCenter.x) * (current.x - previous.x)
                            + (previous.y - previousCenter.y) * (current.y - previous.y)
            if travel > Self.tapAllowance || (!ending && travel > Self.motionThreshold && progression > 0) {
                phase = .moving
                tapContacts.removeAll(keepingCapacity: true)
                lastTap = nil
            }
        case .twoFingers:
            classifyTwoFingers(at: current, ending: ending)
        case .rightTapEnding where tapContacts.isEmpty:
            phase = .ignored
        case .swiping:
            return recognizeSwipe(at: current)
        default:
            break
        }

        switch phase {
        case .moving:
            defer { previousCenter = current }
            return pointerMove(from: previousCenter, to: current, at: steering.flatMap { timestamps[$0] })
        case .scrolling:
            let dx = current.x - previousCenter.x
            let dy = current.y - previousCenter.y
            previousCenter = current
            guard dx != 0 || dy != 0 else { return [] }
            let scrollPhase: ScrollPhase = scrollStarted ? .changed : .began
            scrollStarted = true
            return [.scroll(dx: dx, dy: dy, phase: scrollPhase)]
        case .pinching:
            return zoomSteps()
        default:
            return []
        }
    }

    mutating func hold(at time: TimeInterval) -> [InputAction] {
        guard let holdDeadline, time >= holdDeadline else { return [] }
        phase = .dragging
        pointerResponse.reset(at: time)
        tapContacts.removeAll(keepingCapacity: true)
        lastTap = nil
        return [.dragBegin]
    }

    mutating func end(_ ended: [Int: CGPoint], at time: TimeInterval,
                      timestamps: [Int: TimeInterval] = [:]) -> [InputAction] {
        guard ended.keys.contains(where: { contacts[$0] != nil }) else { return [] }
        let steering = contactOrder.last
        var actions = move(ended, ending: true, timestamps: timestamps)
        actions += finishScroll(.ended)
        let point = center
        for id in ended.keys where contacts[id] != nil {
            tapContacts[id]?.up = timestamps[id] ?? time
            contacts.removeValue(forKey: id)
        }
        contactOrder.removeAll { ended[$0] != nil }
        if !contacts.isEmpty {
            if phase == .dragging, let steering, ended[steering] != nil {
                pointerResponse.reset(at: timestamps[steering] ?? time)
            }
            // In a drag, the newest surviving contact already has its own
            // up-to-date position. A handoff produces zero pointer movement.
            if phase != .dragging {
                phase = phase == .twoFingers && tapContacts.count == 2 ? .rightTapEnding : .ignored
            }
            return actions
        }

        switch phase {
        case .oneFinger:
            if let tap = tapContacts.values.first, let up = tap.up, (0..<Self.holdDuration).contains(up - tap.down) {
                let double = lastTap.map { (0...0.34).contains(up - $0.time) && Self.distance(point, $0.point) <= 24 } ?? false
                actions.append(.click(count: double ? 2 : 1))
                lastTap = double ? nil : (up, point)
            } else {
                lastTap = nil
            }
        case .twoFingers, .rightTapEnding:
            if isRightTap { actions.append(.rightClick) }
        case .dragging:
            actions.append(.dragEnd)
        default:
            break
        }
        phase = .idle
        tapContacts.removeAll(keepingCapacity: true)
        origins.removeAll()
        return actions
    }

    // A system interruption can cancel only some fingers. Absorb the rest of
    // that gesture until their real lifts so a later finger cannot start a click.
    mutating func cancelContacts(_ ids: Set<Int>) -> [InputAction] {
        guard ids.contains(where: { contacts[$0] != nil }) else { return [] }
        if contacts.keys.allSatisfy(ids.contains) { return cancel() }
        for id in ids { contacts.removeValue(forKey: id) }
        contactOrder.removeAll(where: ids.contains)
        tapContacts.removeAll(keepingCapacity: true)
        phase = .ignored
        lastTap = nil
        return finishScroll(.cancelled) + [.releaseAll]
    }

    mutating func cancel() -> [InputAction] {
        let active = !contacts.isEmpty
        let scrollEnd = finishScroll(.cancelled)
        self = GestureEngine(supportsNavigationGestures: supportsNavigationGestures,
                             pointerPointsPerMillimeter: pointerPointsPerMillimeter)
        return active ? scrollEnd + [.releaseAll] : []
    }

    private mutating func finishScroll(_ phase: ScrollPhase) -> [InputAction] {
        guard scrollStarted else { return [] }
        scrollStarted = false
        return [.scroll(dx: 0, dy: 0, phase: phase)]
    }

    private var isRightTap: Bool {
        var iterator = tapContacts.values.makeIterator()
        guard let a = iterator.next(), let b = iterator.next(), let aUp = a.up, let bUp = b.up else { return false }
        let overlap = min(aUp, bUp) - max(a.down, b.down)
        let duration = max(aUp, bUp) - min(a.down, b.down)
        return abs(a.down - b.down) <= Self.maximumLandingSkew && overlap >= Self.minimumOverlap && duration <= 0.34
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
        // A final sample on lift can differ from the last stationary position.
        // Require the full tap allowance when that sample alone would start motion.
        let threshold = ending ? Self.tapAllowance : Self.motionThreshold
        guard let first = contactOrder.first, let last = contactOrder.last,
              let startA = origins[first], let startB = origins[last],
              let pointA = contacts[first], let pointB = contacts[last] else { return }
        let a = CGVector(dx: pointA.x - startA.x, dy: pointA.y - startA.y)
        let b = CGVector(dx: pointB.x - startB.x, dy: pointB.y - startB.y)
        let travelA = hypot(a.dx, a.dy), travelB = hypot(b.dx, b.dy)
        guard max(travelA, travelB) > threshold else {
            pendingPinchSpan = nil
            return
        }
        guard supportsNavigationGestures else {
            phase = .scrolling
            return
        }
        let bothMoved = min(travelA, travelB) > Self.motionThreshold
        let parallel = bothMoved && a.dx * b.dx + a.dy * b.dy > 0
        let translation = Self.distance(current, previousCenter)
        let distance = span
        let separation = abs(distance - zoomReference)
        if !parallel && separation >= Self.tapAllowance && separation > 1.4 * translation {
            // One sample from just one finger can also be the first half of
            // a parallel scroll. Allow an anchored pinch on continued motion.
            let continued = pendingPinchSpan.map { abs(distance - $0) >= 2 } ?? false
            if bothMoved || continued || ending { phase = .pinching }
            else if pendingPinchSpan == nil { pendingPinchSpan = distance }
        } else {
            pendingPinchSpan = nil
            let scrollThreshold = bothMoved ? threshold : Self.tapAllowance
            if translation > scrollThreshold && (parallel || translation >= 0.7 * separation) { phase = .scrolling }
        }
    }

    private mutating func zoomSteps() -> [InputAction] {
        let distance = span
        var actions: [InputAction] = []
        // Respond before an entire zoom level has been traversed. The trigger is
        // larger than sqrt(zoomStep), leaving a dead band at each level boundary.
        while distance >= zoomReference * Self.zoomTrigger {
            zoomReference *= Self.zoomStep
            actions.append(.gesture(.zoomIn))
        }
        while distance <= zoomReference / Self.zoomTrigger {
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

    private mutating func pointerMove(from previous: CGPoint, to point: CGPoint, at time: TimeInterval?) -> [InputAction] {
        guard point != previous else { return [] }
        let dx = point.x - previous.x, dy = point.y - previous.y
        guard let pointerPointsPerMillimeter else { return [.move(dx: dx, dy: dy)] }
        let scale = pointerResponse.scale(dx: dx, dy: dy, at: time, pointsPerMillimeter: pointerPointsPerMillimeter)
        return [.move(dx: dx * scale, dy: dy * scale)]
    }

    private static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        hypot(a.x - b.x, a.y - b.y)
    }
}

/// Maps measured finger speed (mm/s) to cursor travel (Mac display points/mm).
/// Only real displacements produce output; filtering the speed never adds motion after lift.
private struct UnfoldedPointerResponse {
    private var lastTime: TimeInterval?
    private var speed: CGFloat?
    private var lastDirection = CGVector.zero

    mutating func reset(at time: TimeInterval) {
        lastTime = time
        speed = nil
        lastDirection = .zero
    }

    mutating func scale(dx: CGFloat, dy: CGFloat, at time: TimeInterval?, pointsPerMillimeter: CGFloat) -> CGFloat {
        guard pointsPerMillimeter.isFinite, pointsPerMillimeter > 0 else { return 1 }
        let elapsed = time.flatMap { t in lastTime.map { t - $0 } }
        let reversed = lastDirection.dx * dx + lastDirection.dy * dy < 0
        if reversed { speed = nil }
        if let time, time.isFinite, let elapsed, elapsed > 0 {
            let instant = hypot(dx, dy) / pointsPerMillimeter / max(0.001, elapsed)
            let mix = -expm1(-elapsed / 0.016)
            if let previous = speed, elapsed < 0.10 { speed = previous + (instant - previous) * mix }
            else { speed = instant }
        }
        if let time, time.isFinite { lastTime = max(lastTime ?? time, time) }
        lastDirection = CGVector(dx: dx, dy: dy)
        return Self.travel(at: speed ?? 0) / pointsPerMillimeter
    }

    // Median native MacBook cursor travel per millimeter, by measured finger speed.
    private static let knots: [(speed: CGFloat, travel: CGFloat)] = [
        (22.1, 4.93), (55, 6.52), (104.6, 9.5), (157, 13.17), (261.6, 19.31), (342.8, 23.23)
    ]

    private static func travel(at speed: CGFloat) -> CGFloat {
        for (a, b) in zip(knots, knots.dropFirst()) where speed < b.speed {
            let fraction = max(0, (speed - a.speed) / (b.speed - a.speed))
            return a.travel + (b.travel - a.travel) * fraction
        }
        return knots[knots.count - 1].travel
    }
}

/// Fits the shared window into the available drawing surface without stretching it.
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
}
