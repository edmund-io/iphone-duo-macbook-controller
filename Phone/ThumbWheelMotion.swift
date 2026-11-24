import Foundation

/// One thumb owns one vertical scroll from first movement through the end of its flick.
struct ThumbWheelMotion {
    private var origin: CGPoint?
    private var samples: [(time: TimeInterval, y: CGFloat)] = []
    private var previousY: CGFloat = 0
    private var scrolling = false
    private var velocity = 0.0
    private var previousTick: TimeInterval?

    var coasting: Bool { previousTick != nil }

    mutating func begin(_ point: CGPoint, at time: TimeInterval) -> [InputAction] {
        let actions = finish(.cancelled)
        origin = point
        previousY = point.y
        samples = [(time, point.y)]
        return actions
    }

    mutating func move(_ point: CGPoint, at time: TimeInterval) -> [InputAction] {
        guard let origin else { return [] }
        if let last = samples.last, time == last.time {
            samples[samples.count - 1].y = point.y
        } else if samples.last.map({ time > $0.time }) ?? true {
            samples.append((time, point.y))
        }
        while samples.count > 1 && time - samples[0].time > 0.085 { samples.removeFirst() }
        if !scrolling {
            let dy = abs(point.y - origin.y)
            guard dy >= 4 && dy > abs(point.x - origin.x) else { return [] }
        }
        let delta = point.y - previousY
        guard delta != 0 else { return [] }
        previousY = point.y
        let phase: ScrollPhase = scrolling ? .changed : .began
        scrolling = true
        return [.scroll(dx: 0, dy: delta, phase: phase)]
    }

    mutating func end(_ point: CGPoint, at time: TimeInterval) -> [InputAction] {
        guard origin != nil else { return [] }
        var actions = move(point, at: time)
        origin = nil
        if scrolling, let first = samples.first, time - first.time >= 0.014 {
            velocity = min(3200, max(-3200, (point.y - first.y) / (time - first.time)))
        }
        samples.removeAll(keepingCapacity: true)
        if scrolling && abs(velocity) >= 230 {
            previousTick = time
        } else {
            actions += finish(.ended)
        }
        return actions
    }

    mutating func tick(at time: TimeInterval) -> [InputAction] {
        guard let previousTick, time > previousTick else { return [] }
        let dt = time - previousTick
        guard dt < 0.12 else { return finish(.ended) }
        // Integrate an exponential velocity decay so travel is independent of refresh rate.
        let decay = 3.0
        let next = velocity * exp(-decay * dt)
        let delta = (velocity - next) / decay
        velocity = next
        self.previousTick = time
        var actions: [InputAction] = [.scroll(dx: 0, dy: delta, phase: .changed)]
        if abs(next) < 8 { actions += finish(.ended) }
        return actions
    }

    mutating func finish(_ phase: ScrollPhase) -> [InputAction] {
        let actions: [InputAction] = scrolling ? [.scroll(dx: 0, dy: 0, phase: phase)] : []
        self = ThumbWheelMotion()
        return actions
    }
}
