import CoreGraphics
import Foundation

/// Interprets complete contact sequences so lifting one finger after scrolling never clicks.
struct GestureEngine {
    static let holdDuration: TimeInterval = 0.46
    private static let slop: CGFloat = 6
    private enum Phase { case idle, oneFinger, moving, dragging, twoFingers, scrolling, rightTapEnding, ignored }

    private var phase = Phase.idle
    private var contacts: [Int: CGPoint] = [:]
    private var origins: [Int: CGPoint] = [:]
    private var previousCenter = CGPoint.zero
    private var started: TimeInterval = 0
    private var lastTap: (time: TimeInterval, point: CGPoint)?

    mutating func begin(_ new: [Int: CGPoint], at time: TimeInterval) -> [InputAction] {
        guard !new.isEmpty else { return [] }
        let wasEmpty = contacts.isEmpty
        contacts.merge(new) { _, new in new }
        var actions: [InputAction] = []
        if wasEmpty {
            started = time
            phase = .oneFinger
            origins = contacts
        } else if phase == .dragging {
            actions.append(.dragEnd)
            phase = .ignored
        }

        if contacts.count == 2 && (phase == .oneFinger || phase == .moving) {
            // Set the scroll baseline when the second finger lands. A finger
            // that already moved the cursor cannot turn into a secondary tap.
            phase = phase == .moving ? .scrolling : .twoFingers
            origins = contacts
        } else if contacts.count > 2 || (!wasEmpty && phase == .rightTapEnding) {
            phase = .ignored
        }
        if contacts.count > 1 { lastTap = nil }
        previousCenter = center
        return actions
    }

    mutating func move(_ updates: [Int: CGPoint]) -> [InputAction] {
        for (id, point) in updates where contacts[id] != nil { contacts[id] = point }
        guard !contacts.isEmpty else { return [] }
        let current = center
        let dx = Double(current.x - previousCenter.x)
        let dy = Double(current.y - previousCenter.y)
        let exceededSlop = contacts.contains { id, point in
            origins[id].map { Self.distance(point, $0) > Self.slop } ?? false
        }
        switch phase {
        case .oneFinger where exceededSlop:
            phase = .moving
            lastTap = nil
        case .twoFingers where exceededSlop:
            phase = .scrolling
        case .rightTapEnding where exceededSlop:
            phase = .ignored
        default:
            break
        }
        switch phase {
        case .moving, .dragging:
            previousCenter = current
            return dx == 0 && dy == 0 ? [] : [.move(dx: dx, dy: dy)]
        case .scrolling:
            previousCenter = current
            return dx == 0 && dy == 0 ? [] : [.scroll(dx: dx, dy: dy)]
        default:
            return []
        }
    }

    mutating func hold(at time: TimeInterval) -> [InputAction] {
        guard phase == .oneFinger, time >= started + Self.holdDuration else { return [] }
        phase = .dragging
        previousCenter = center
        lastTap = nil
        return [.dragBegin]
    }

    mutating func end(_ ended: [Int: CGPoint], at time: TimeInterval) -> [InputAction] {
        guard !ended.isEmpty, ended.keys.contains(where: { contacts[$0] != nil }) else { return [] }
        var actions = move(ended)
        let point = center
        ended.keys.forEach { contacts.removeValue(forKey: $0) }
        if contacts.isEmpty {
            switch phase {
            case .oneFinger where time - started < Self.holdDuration:
                let double = lastTap.map { time - $0.time <= 0.34 && Self.distance(point, $0.point) <= 24 } ?? false
                actions.append(.click(count: double ? 2 : 1))
                lastTap = double ? nil : (time, point)
            case .twoFingers, .rightTapEnding:
                if time - started <= 0.34 { actions.append(.rightClick) }
            case .dragging:
                actions.append(.dragEnd)
            default:
                break
            }
            phase = .idle
            origins.removeAll()
        } else {
            phase = phase == .twoFingers ? .rightTapEnding : .ignored
        }
        return actions
    }

    mutating func cancel() -> [InputAction] {
        let active = !contacts.isEmpty
        self = GestureEngine()
        return active ? [.releaseAll] : []
    }

    private var center: CGPoint {
        guard !contacts.isEmpty else { return .zero }
        let sum = contacts.values.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.x, y: $0.y + $1.y) }
        return CGPoint(x: sum.x / CGFloat(contacts.count), y: sum.y / CGFloat(contacts.count))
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
