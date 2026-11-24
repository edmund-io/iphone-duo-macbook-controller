import CoreGraphics
import Foundation

@main
enum GestureTests {
    static func main() {
        var gesture = GestureEngine()
        let first = [1: CGPoint(x: 20, y: 40)]
        let second = [2: CGPoint(x: 70, y: 40)]
        let both = first.merging(second) { _, new in new }

        precondition(gesture.begin(first, at: 0).isEmpty)
        precondition(gesture.end(first, at: 0.08) == [.click(count: 1)])
        precondition(gesture.begin(first, at: 0.13).isEmpty)
        precondition(gesture.end(first, at: 0.20) == [.click(count: 2)])
        precondition(gesture.begin(first, at: 0.26).isEmpty)
        precondition(gesture.end(first, at: 0.30) == [.click(count: 1)])

        precondition(gesture.begin(first, at: 1).isEmpty)
        precondition(gesture.move([1: CGPoint(x: 22, y: 40)]).isEmpty)
        precondition(gesture.move([1: CGPoint(x: 31, y: 38)]) == [.move(dx: 11, dy: -2)])
        precondition(gesture.move(first) == [.move(dx: -11, dy: 2)])
        precondition(gesture.begin(second, at: 1.1).isEmpty)
        precondition(gesture.end(both, at: 1.2).isEmpty)

        precondition(gesture.begin(first, at: 2).isEmpty)
        precondition(gesture.begin(second, at: 2.03).isEmpty)
        precondition(gesture.end(first, at: 2.1).isEmpty)
        precondition(gesture.end(second, at: 2.17) == [.rightClick])
        precondition(gesture.begin(both, at: 3).isEmpty)
        precondition(gesture.end(both, at: 3.12) == [.rightClick])

        precondition(gesture.begin(both, at: 4).isEmpty)
        let scrolled = [1: CGPoint(x: 32, y: 62), 2: CGPoint(x: 82, y: 62)]
        precondition(gesture.move(scrolled) == [.scroll(dx: 12, dy: 22, phase: .began)])
        precondition(gesture.end([1: scrolled[1]!], at: 4.1) == [.scroll(dx: 0, dy: 0, phase: .ended)])
        precondition(gesture.move(second).isEmpty)
        precondition(gesture.end(second, at: 4.21).isEmpty)

        precondition(gesture.begin(first, at: 5).isEmpty)
        precondition(gesture.hold(at: 5.1).isEmpty)
        precondition(gesture.hold(at: 5.5) == [.dragBegin])
        precondition(gesture.hold(at: 5.6).isEmpty)
        precondition(gesture.move([1: CGPoint(x: 21, y: 41)]) == [.move(dx: 1, dy: 1)])
        precondition(gesture.end([1: CGPoint(x: 21, y: 41)], at: 6) == [.dragEnd])

        precondition(gesture.begin(first, at: 7).isEmpty)
        precondition(gesture.hold(at: 7.5) == [.dragBegin])
        precondition(gesture.cancel() == [.releaseAll])
        precondition(gesture.end(first, at: 7.6).isEmpty)
        precondition(gesture.cancel().isEmpty)

        precondition(gesture.begin(both, at: 9).isEmpty)
        precondition(gesture.begin([3: .zero], at: 9.02).isEmpty)
        precondition(gesture.end([3: .zero], at: 9.07).isEmpty)
        precondition(gesture.end(both, at: 9.1).isEmpty)

        let area = DrawingArea(bounds: CGRect(x: 10, y: 20, width: 200, height: 200), aspectRatio: 2)
        precondition(area.rect == CGRect(x: 10, y: 70, width: 200, height: 100))
        precondition(DrawingArea(bounds: .zero, aspectRatio: 1).rect.isEmpty)

        testDragHandoffs()
        testTapContactTiming()
        testSlowMovement()
        testUnfoldedPointerResponse()
        testPinchAndScroll()
        testSwipes()
        testTapsAfterSpaceSwipe()
        testOlderReceiver()
        testCanvasViewport()
        print("Trackpad gesture, drawing-area, and window canvas viewport checks passed.")
    }

    private static func testTapContactTiming() {
        let left = [1: CGPoint(x: 10, y: 20)]
        let right = [2: CGPoint(x: 65, y: 20)]
        let pair = left.merging(right) { _, new in new }

        for navigation in [true, false] {
            var gesture = GestureEngine(supportsNavigationGestures: navigation)

            // Even with a delayed callback, the lift itself must emit the primary click.
            _ = gesture.begin(left, at: 1.01, timestamps: [1: 1.00])
            precondition(gesture.end(left, at: 1.54, timestamps: [1: 1.08]) == [.click(count: 1)])
            _ = gesture.begin(left, at: 1.55, timestamps: [1: 1.16])
            precondition(gesture.end(left, at: 1.56, timestamps: [1: 1.22]) == [.click(count: 2)])

            // A staggered lift still belongs to one right-click, whichever finger leaves first.
            for firstUp in [1, 2] {
                var chord = GestureEngine(supportsNavigationGestures: navigation)
                _ = chord.begin(pair, at: 3.04, timestamps: [1: 3.00, 2: 3.02])
                let other = firstUp == 1 ? 2 : 1
                precondition(chord.end([firstUp: pair[firstUp]!], at: 3.30, timestamps: [firstUp: 3.09]).isEmpty)
                precondition(chord.end([other: pair[other]!], at: 3.50, timestamps: [other: 3.13]) == [.rightClick])
            }

            // UIKit can deliver both locations together even if their actual downs or lifts differ.
            // This late brush shared the pad with the first finger for just eight milliseconds.
            _ = gesture.begin(pair, at: 4.28, timestamps: [1: 4.00, 2: 4.27])
            precondition(gesture.end(pair, at: 4.32, timestamps: [1: 4.278, 2: 4.30]).isEmpty)

            // Nearby landings alone do not make a chord: the second touch must overlap the first.
            _ = gesture.begin(left, at: 5.00)
            _ = gesture.begin(right, at: 5.04)
            precondition(gesture.end(left, at: 5.09, timestamps: [1: 5.041]).isEmpty)
            precondition(gesture.end(right, at: 5.11).isEmpty)

            // No waiting for a possible future second finger: two disjoint taps are primary.
            _ = gesture.begin(left, at: 6.00)
            precondition(gesture.end(left, at: 6.08) == [.click(count: 1)])
            _ = gesture.begin(right, at: 6.081)
            precondition(gesture.end(right, at: 6.16) == [.click(count: 1)])

            // Ample overlap does not rescue a second finger that landed much too late.
            _ = gesture.begin(left, at: 7.00)
            _ = gesture.begin(right, at: 7.16)
            precondition(gesture.end(pair, at: 7.24).isEmpty)

            // A last finger still down after a partial cancellation must drain before a new tap.
            _ = gesture.begin(pair, at: 8.00)
            precondition(gesture.cancelContacts([1]) == [.releaseAll])
            let newFinger = [3: CGPoint(x: 40, y: 20)]
            _ = gesture.begin(newFinger, at: 8.04)
            precondition(gesture.end(right, at: 8.06).isEmpty)
            precondition(gesture.end(newFinger, at: 8.09).isEmpty)
            _ = gesture.begin(left, at: 8.10)
            precondition(gesture.cancelContacts([2]).isEmpty)
            precondition(gesture.end(left, at: 8.18) == [.click(count: 1)])
        }

        // A finger can drift far enough to disqualify a tap across the second landing,
        // even if each half of its excursion stays within the tap allowance.
        var gesture = GestureEngine()
        _ = gesture.begin(left, at: 0)
        precondition(gesture.move([1: CGPoint(x: 14, y: 20)]).isEmpty)
        _ = gesture.begin(right, at: 0.02)
        precondition(gesture.move([1: CGPoint(x: 17, y: 20)]).isEmpty)
        precondition(gesture.move([1: CGPoint(x: 14, y: 20)]).isEmpty)
        precondition(gesture.end(pair, at: 0.10).isEmpty)
    }

    private static func testCanvasViewport() {
        var view = CanvasViewport()
        let bounds = CGRect(x: 20, y: 40, width: 400, height: 400)
        let size = CGSize(width: 1600, height: 800)
        view.fit(bounds: bounds, imageSize: size)
        let fitted = CGRect(x: 20, y: 140, width: 400, height: 200)
        precondition(view.imageRect == fitted)
        precondition(view.normalized(CGPoint(x: 200, y: 139)) == nil)
        for fraction in [CGPoint(x: 0.02, y: 0.02), CGPoint(x: 0.98, y: 0.02),
                         CGPoint(x: 0.5, y: 0.5), CGPoint(x: 0.02, y: 0.98), CGPoint(x: 0.98, y: 0.98)] {
            let tip = CGPoint(x: fitted.minX + fitted.width * fraction.x, y: fitted.minY + fitted.height * fraction.y)
            guard let unit = view.normalized(tip) else { fatalError("Lost target in fitted image") }
            precondition(hypot(unit.x - fraction.x, unit.y - fraction.y) < 1e-9)
        }
        let center = CGPoint(x: 220, y: 240)
        let pan = CGPoint(x: 260, y: 250)
        let before = view.normalized(center)
        view.navigate(from: center, to: pan, scale: 3)
        precondition(view.normalized(pan) == before)
        precondition(view.normalized(CGPoint(x: 19, y: 190)) == nil)
        view.navigate(from: center, to: CGPoint(x: -5000, y: -5000), scale: 1)
        precondition(view.imageRect.maxX == bounds.maxX && view.imageRect.maxY == bounds.maxY)
        view.navigate(from: center, to: center, scale: 0.01)
        precondition(view.imageRect == fitted)
        view.navigate(from: center, to: center, scale: 2)
        view.fit(bounds: bounds, imageSize: size)
        precondition(view.imageRect == fitted)
        view.fit(bounds: CGRect(x: 0, y: 0, width: 200, height: 400), imageSize: size)
        precondition(view.imageRect == CGRect(x: 0, y: 150, width: 200, height: 100))
        view.fit(bounds: .zero, imageSize: .zero)
        precondition(view.normalized(.zero) == nil)
    }

    private static func testDragHandoffs() {
        var gesture = GestureEngine()
        let first = [1: CGPoint(x: 10, y: 20)]
        let second = [2: CGPoint(x: 410, y: 300)]
        precondition(gesture.begin(first, at: 0).isEmpty)
        precondition(gesture.hold(at: 0.5) == [.dragBegin])
        precondition(gesture.move([1: CGPoint(x: 18, y: 20)]) == [.move(dx: 8, dy: 0)])
        precondition(gesture.begin(second, at: 0.6).isEmpty)
        precondition(gesture.hold(at: 1.1).isEmpty)
        precondition(gesture.move([1: CGPoint(x: 30, y: 20)]).isEmpty)
        precondition(gesture.move([2: CGPoint(x: 423, y: 303)]) == [.move(dx: 13, dy: 3)])
        precondition(gesture.end([1: CGPoint(x: 30, y: 20)], at: 1.2).isEmpty)
        precondition(gesture.move([2: CGPoint(x: 425, y: 301)]) == [.move(dx: 2, dy: -2)])

        // Replant the first finger on the far side. Releasing the steering
        // finger returns control to the last observed position of the other.
        precondition(gesture.begin([1: CGPoint(x: 80, y: 50)], at: 1.3).isEmpty)
        precondition(gesture.move([2: CGPoint(x: 426, y: 302)]).isEmpty)
        precondition(gesture.end([1: CGPoint(x: 86, y: 48)], at: 1.4) == [.move(dx: 6, dy: -2)])
        precondition(gesture.move([2: CGPoint(x: 433, y: 301)]) == [.move(dx: 7, dy: -1)])
        precondition(gesture.end([2: CGPoint(x: 433, y: 301)], at: 1.5) == [.dragEnd])

        precondition(gesture.begin(first, at: 2).isEmpty)
        precondition(gesture.hold(at: 2.5) == [.dragBegin])
        precondition(gesture.begin(second, at: 2.6).isEmpty)
        let both = first.merging(second) { _, new in new }
        precondition(gesture.end(both, at: 2.7) == [.dragEnd])
        precondition(gesture.end(both, at: 2.8).isEmpty)
        precondition(gesture.begin(first, at: 3).isEmpty)
        precondition(gesture.hold(at: 3.5) == [.dragBegin])
        precondition(gesture.begin(second, at: 3.6).isEmpty)
        precondition(gesture.begin([3: .zero, 4: CGPoint(x: 100, y: 0)], at: 3.7).isEmpty)
        precondition(gesture.move([4: CGPoint(x: 150, y: 0)]) == [.move(dx: 50, dy: 0)])
        precondition(gesture.cancel() == [.releaseAll])
        precondition(gesture.move(first).isEmpty && gesture.end(second, at: 3.8).isEmpty)
        precondition(gesture.cancel().isEmpty)
    }

    private static func pair(_ left: CGFloat, _ right: CGFloat, y: CGFloat = 0) -> [Int: CGPoint] {
        [1: CGPoint(x: left, y: y), 2: CGPoint(x: right, y: y)]
    }

    private static func testUnfoldedPointerResponse() {
        let first = [1: CGPoint.zero]
        func move(_ engine: inout GestureEngine, x: Double, time: Double, id: Int = 1) -> Double {
            let result = engine.move([id: CGPoint(x: x, y: 0)], timestamps: [id: time])
            guard result.count == 1, case let .move(dx, dy) = result[0], dy == 0 else {
                preconditionFailure("Expected a horizontal pointer movement")
            }
            return dx
        }
        func stroke(duration: Double, folded: Bool = false) -> Double {
            var engine = GestureEngine(pointerPointsPerMillimeter: folded ? nil : 5)
            // Sensor times drive the curve even if OS callbacks arrive much later.
            _ = engine.begin(first, at: 8, timestamps: [1: 0])
            let dx = move(&engine, x: 12, time: duration)
            precondition(engine.end([1: CGPoint(x: 12, y: 0)], at: 9, timestamps: [1: duration]).isEmpty)
            return dx
        }
        precondition(stroke(duration: 0.005) > stroke(duration: 0.25))
        precondition(stroke(duration: 0.005, folded: true) == 12)
        precondition(stroke(duration: 0.25, folded: true) == 12)

        var engine = GestureEngine(pointerPointsPerMillimeter: 5)
        _ = engine.begin(first, at: 0)
        _ = move(&engine, x: 50, time: 0.01)
        // A reversal or a new touch never carries speed across the boundary.
        let reversed = move(&engine, x: 38, time: 0.26)
        precondition(abs(reversed + stroke(duration: 0.25)) < 0.000001)
        precondition(engine.cancel() == [.releaseAll])
        _ = engine.begin(first, at: 4)
        precondition(engine.end(first, at: 4.08) == [.click(count: 1)])

        _ = engine.begin(first, at: 5)
        precondition(engine.hold(at: 5.46) == [.dragBegin])
        _ = move(&engine, x: 70, time: 5.47)
        precondition(engine.begin([2: CGPoint(x: 400, y: 0)], at: 6).isEmpty)
        let afterHandoff = move(&engine, x: 412, time: 6.25, id: 2)
        precondition(abs(afterHandoff - stroke(duration: 0.25)) < 0.000001)
        precondition(engine.end([2: CGPoint(x: 412, y: 0)], at: 6.4).isEmpty)
        precondition(engine.end([1: CGPoint(x: 70, y: 0)], at: 6.5) == [.dragEnd])
        _ = engine.begin(pair(0,100), at: 7)
        precondition(engine.move(pair(0,100,y:5), timestamps: [1:7.01, 2:7.01]) == [.scroll(dx:0,dy:5,phase:.began)])
    }

    private static func testSlowMovement() {
        var gesture = GestureEngine()
        _ = gesture.begin([1: .zero], at: 0)
        precondition(gesture.move([1: CGPoint(x: 0.75, y: 0)]).isEmpty)
        precondition(gesture.move([1: CGPoint(x: 1.5, y: 0)]).isEmpty)
        precondition(gesture.move([1: CGPoint(x: 2.25, y: 0)]) == [.move(dx: 2.25, dy: 0)])
        precondition(gesture.move([1: CGPoint(x: 2.5, y: 0)]) == [.move(dx: 0.25, dy: 0)])
        precondition(gesture.hold(at: 0.6).isEmpty)
        precondition(gesture.end([1: CGPoint(x: 2.5, y: 0)], at: 0.7).isEmpty)

        // Tiny live jitter and a small change only on lift still give one click.
        _ = gesture.begin([1: .zero], at: 1)
        precondition(gesture.move([1: CGPoint(x: -0.75, y: 1)]).isEmpty)
        precondition(gesture.end([1: CGPoint(x: 4, y: 0)], at: 1.1) == [.click(count: 1)])
        _ = gesture.begin([1: .zero], at: 1.6)
        precondition(gesture.move([1: CGPoint(x: 3, y: 0)]).isEmpty)
        precondition(gesture.end([1: CGPoint(x: 3, y: 0)], at: 1.7) == [.click(count: 1)])
        _ = gesture.begin(pair(0, 100), at: 2)
        precondition(gesture.move([1: CGPoint(x: 0, y: 4.5)]).isEmpty)
        precondition(gesture.end(pair(0, 100, y: 4.5), at: 2.1) == [.rightClick])
        _ = gesture.begin(pair(0, 100), at: 3)
        precondition(gesture.move(pair(0, 100, y: 2.25)) == [.scroll(dx: 0, dy: 2.25, phase: .began)])
        precondition(gesture.move(pair(0, 100, y: 2.5)) == [.scroll(dx: 0, dy: 0.25, phase: .changed)])
        precondition(gesture.end(pair(0, 100, y: 3), at: 3.1) == [.scroll(dx: 0, dy: 0.5, phase: .changed),
                                                                     .scroll(dx: 0, dy: 0, phase: .ended)])
        precondition(gesture.cancel().isEmpty)
    }

    private static func testPinchAndScroll() {
        var gesture = GestureEngine()
        let initial = pair(0, 100)
        precondition(gesture.begin(initial, at: 0).isEmpty)
        precondition(gesture.move(pair(-3, 103)).isEmpty)
        precondition(gesture.move(pair(-6.5, 106.5)) == [.gesture(.zoomIn)])
        precondition(gesture.move(pair(-5, 105)).isEmpty)
        precondition(gesture.move(pair(-11, 111)).isEmpty)
        precondition(gesture.move(pair(-9, 109)).isEmpty)
        precondition(gesture.move(pair(-24, 124)) == [.gesture(.zoomIn)])
        precondition(gesture.move(pair(-1, 101)) == [.gesture(.zoomOut), .gesture(.zoomOut)])
        precondition(gesture.move(pair(10, 90)) == [.gesture(.zoomOut)])
        precondition(gesture.move(pair(10, 90, y: 60)).isEmpty)
        precondition(gesture.end([1: CGPoint(x: 10, y: 60)], at: 0.2).isEmpty)
        precondition(gesture.end([2: CGPoint(x: 90, y: 60)], at: 0.23).isEmpty)

        precondition(gesture.begin(initial, at: 1).isEmpty)
        precondition(gesture.move(pair(3, 103, y: 3)) == [.scroll(dx: 3, dy: 3, phase: .began)])
        precondition(gesture.move(pair(4, 104, y: 20)) == [.scroll(dx: 1, dy: 17, phase: .changed)])
        precondition(gesture.move(pair(-30, 138, y: 20)).isEmpty)
        precondition(gesture.move(pair(-29, 139, y: 18)) == [.scroll(dx: 1, dy: -2, phase: .changed)])
        precondition(gesture.begin([3: .zero], at: 1.1) == [.scroll(dx: 0, dy: 0, phase: .cancelled)])
        precondition(gesture.move([1: CGPoint(x: 80, y: 18), 2: CGPoint(x: 180, y: 18), 3: CGPoint(x: 100, y: 0)]).isEmpty)
        precondition(gesture.cancel() == [.releaseAll])

        // Subthreshold pinching may disqualify a tap without producing zoom.
        precondition(gesture.begin(initial, at: 2).isEmpty)
        precondition(gesture.move(pair(4, 96)).isEmpty)
        precondition(gesture.end(pair(4, 96), at: 2.1).isEmpty)
        precondition(gesture.begin(pair(50, 50), at: 3).isEmpty)
        precondition(gesture.move(pair(49, 51)).isEmpty)
        precondition(gesture.cancel() == [.releaseAll])

        // UIKit may deliver one horizontal movement before the other finger's.
        precondition(gesture.begin(initial, at: 4).isEmpty)
        precondition(gesture.move([1: CGPoint(x: 23, y: 0)]).isEmpty)
        precondition(gesture.move([2: CGPoint(x: 123, y: 0)]) == [.scroll(dx: 23, dy: 0, phase: .began)])
        precondition(gesture.cancel() == [.scroll(dx: 0, dy: 0, phase: .cancelled), .releaseAll])
        precondition(gesture.begin(initial, at: 5).isEmpty)
        precondition(gesture.move([2: CGPoint(x: 122, y: 0)]).isEmpty)
        precondition(gesture.move([2: CGPoint(x: 126, y: 0)]) == [.gesture(.zoomIn)])
        precondition(gesture.end(pair(0, 126), at: 5.2).isEmpty)
    }

    private static func chord(_ count: Int, dx: CGFloat = 0, dy: CGFloat = 0) -> [Int: CGPoint] {
        Dictionary(uniqueKeysWithValues: (1...count).map { ($0, CGPoint(x: CGFloat($0 * 30) + dx, y: 80 + dy)) })
    }

    private static func testSwipes() {
        let swipes: [(Int, CGFloat, CGFloat, NavigationGesture)] = [
            (3, -54, 3, .spaceRight), (3, 60, -6, .spaceLeft),
            (3, 2, -44, .missionControl), (3, -5, 50, .appExpose),
            (4, 70, 8, .back), (4, -48, 0, .forward)
        ]
        for (count, dx, dy, expected) in swipes {
            var gesture = GestureEngine()
            precondition(gesture.begin(chord(count), at: 0).isEmpty)
            precondition(gesture.move(chord(count, dx: dx / 2, dy: dy / 2)).isEmpty)
            precondition(gesture.move(chord(count, dx: dx, dy: dy)) == [.gesture(expected)])
            precondition(gesture.move(chord(count, dx: 2 * dx, dy: 2 * dy)).isEmpty)
            precondition(gesture.end([1: .zero], at: 0.13).isEmpty)
            precondition(gesture.end(chord(count), at: 0.2).isEmpty)
        }

        var gesture = GestureEngine()
        precondition(gesture.begin(chord(2), at: 0).isEmpty)
        precondition(gesture.begin([3: CGPoint(x: 90, y: 80)], at: 0.01).isEmpty)
        precondition(gesture.move(chord(3, dx: 12)).isEmpty)
        precondition(gesture.begin([4: CGPoint(x: 132, y: 80)], at: 0.02).isEmpty)
        precondition(gesture.end(chord(4, dx: 72), at: 0.2) == [.gesture(.back)])
        precondition(gesture.begin(chord(3), at: 1).isEmpty)
        precondition(gesture.move(chord(3, dx: 60, dy: 60)).isEmpty)
        precondition(gesture.end(chord(3, dx: 60, dy: 60), at: 1.1).isEmpty)
        precondition(gesture.begin(chord(4), at: 2).isEmpty)
        precondition(gesture.move(chord(4, dy: 60)).isEmpty)
        precondition(gesture.move(chord(4, dx: 90)).isEmpty)
        precondition(gesture.end(chord(4), at: 2.2).isEmpty)
        precondition(gesture.begin(chord(3), at: 3).isEmpty)
        precondition(gesture.move([1: CGPoint(x: 250, y: 80)]).isEmpty)
        precondition(gesture.end(chord(3), at: 3.2).isEmpty)
        precondition(gesture.begin(chord(5), at: 4).isEmpty)
        precondition(gesture.end(chord(5, dx: 80), at: 4.1).isEmpty)
    }

    private static func testTapsAfterSpaceSwipe() {
        for (dx, expected) in [(CGFloat(-60), NavigationGesture.spaceRight), (60, .spaceLeft)] {
            var gesture = GestureEngine()
            let swiped = chord(3, dx: dx)
            _ = gesture.begin(chord(3), at: 0)
            precondition(gesture.move(swiped) == [.gesture(expected)])

            // One swipe finger lifts and lands again before the others leave.
            let firstFinger = swiped.filter { $0.key == 1 }
            precondition(gesture.end(firstFinger, at: 0.10).isEmpty)
            precondition(gesture.begin(firstFinger, at: 0.12).isEmpty)
            precondition(gesture.end(swiped.filter { $0.key != 1 }, at: 0.14).isEmpty)
            precondition(gesture.end(firstFinger, at: 0.16).isEmpty)

            // Once all fingers are up, fresh taps work immediately with reused IDs.
            _ = gesture.begin(chord(1), at: 0.161)
            precondition(gesture.end(chord(1), at: 0.22) == [.click(count: 1)])
            _ = gesture.begin(chord(2), at: 0.23)
            precondition(gesture.end(chord(2), at: 0.29) == [.rightClick])
        }
    }

    private static func testOlderReceiver() {
        var gesture = GestureEngine(supportsNavigationGestures: false)
        for count in [3, 4] {
            precondition(gesture.begin(chord(count), at: 0).isEmpty)
            precondition(gesture.end(chord(count, dx: 64), at: 0.2).isEmpty)
        }
        precondition(gesture.begin(pair(0, 100), at: 1).isEmpty)
        precondition(gesture.move(pair(0, 140)) == [.scroll(dx: 20, dy: 0, phase: .began)])
        precondition(gesture.cancel() == [.scroll(dx: 0, dy: 0, phase: .cancelled), .releaseAll])
        precondition(!gesture.supportsNavigationGestures)
        precondition(gesture.begin(chord(2), at: 2).isEmpty)
        precondition(gesture.end(chord(2), at: 2.1) == [.rightClick])
        precondition(gesture.begin(pair(0, 100), at: 3).isEmpty)
        precondition(gesture.move([1: CGPoint(x: 8, y: 0)]) == [.scroll(dx: 4, dy: 0, phase: .began)])
        precondition(gesture.cancel() == [.scroll(dx: 0, dy: 0, phase: .cancelled), .releaseAll])
        precondition(gesture.begin([1: .zero], at: 4).isEmpty)
        precondition(gesture.move([1: CGPoint(x: 20, y: 0)]) == [.move(dx: 20, dy: 0)])
        precondition(gesture.begin([2: CGPoint(x: 100, y: 0)], at: 4.1).isEmpty)
        precondition(gesture.move(pair(21, 101)) == [.scroll(dx: 1, dy: 0, phase: .began)])
    }
}
