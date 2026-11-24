import Foundation

@main
enum ThumbWheelTests {
    static func main() {
        var wheel = ThumbWheelMotion()
        let start = CGPoint(x: 20, y: 100)
        let up = CGPoint(x: 20, y: 70)
        precondition(wheel.begin(start, at: 0).isEmpty)
        precondition(wheel.end(start, at: 0.05).isEmpty)
        precondition(wheel.begin(start, at: 1).isEmpty)
        precondition(wheel.end(CGPoint(x: 58, y: 98), at: 1.04).isEmpty)

        // A gentle vertical drag and its final lift include each point of displacement once.
        _ = wheel.begin(start, at: 2)
        precondition(wheel.move(CGPoint(x: 20, y: 80), at: 2.19) == [.scroll(dx: 0, dy: -20, phase: .began)])
        precondition(wheel.end(up, at: 2.25) == [.scroll(dx: 0, dy: -10, phase: .changed),
                                                 .scroll(dx: 0, dy: 0, phase: .ended)])
        precondition(!wheel.coasting)

        // A flick coasts in its release direction even at different frame cadences.
        let at60 = coastDistance(rate: 60)
        let at120 = coastDistance(rate: 120)
        precondition(at60 < -50 && abs(at60 - at120) < 1)

        _ = wheel.begin(start, at: 3)
        _ = wheel.move(up, at: 3.03)
        _ = wheel.end(up, at: 3.033)
        precondition(wheel.coasting)
        precondition(wheel.begin(start, at: 3.04) == [.scroll(dx: 0, dy: 0, phase: .cancelled)])
        precondition(wheel.end(start, at: 3.09).isEmpty && !wheel.coasting)

        // A stationary thumb before release and an interrupted display link must not fling.
        _ = wheel.begin(start, at: 4)
        _ = wheel.move(up, at: 4.025)
        precondition(wheel.end(up, at: 4.3) == [.scroll(dx: 0, dy: 0, phase: .ended)])
        _ = wheel.begin(start, at: 5)
        _ = wheel.end(up, at: 5.03)
        precondition(wheel.tick(at: 5.3) == [.scroll(dx: 0, dy: 0, phase: .ended)])
        precondition(wheel.finish(.cancelled).isEmpty)
        print("Thumb wheel passed: direct drag, flick, refresh rates, touch-to-stop and cancellation.")
    }

    private static func coastDistance(rate: Double) -> Double {
        var wheel = ThumbWheelMotion()
        _ = wheel.begin(CGPoint(x: 0, y: 100), at: 0)
        _ = wheel.move(CGPoint(x: 0, y: 88), at: 0.02)
        _ = wheel.end(CGPoint(x: 0, y: 80), at: 0.03)
        var total = 0.0
        var ended = 0
        for frame in 1...360 {
            for action in wheel.tick(at: 0.03 + Double(frame) / rate) {
                guard case let .scroll(dx, dy, phase) = action, dx == 0, dy <= 0 else { fatalError("Unexpected scroll") }
                total += dy
                if phase == .ended { ended += 1 }
            }
        }
        precondition(ended == 1 && !wheel.coasting)
        return total
    }
}
