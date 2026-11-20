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
        precondition(gesture.move(scrolled) == [.scroll(dx: 12, dy: 22)])
        precondition(gesture.end([1: scrolled[1]!], at: 4.1).isEmpty)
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

        precondition(gesture.begin(first, at: 8).isEmpty)
        precondition(gesture.hold(at: 8.5) == [.dragBegin])
        precondition(gesture.begin(second, at: 8.6) == [.dragEnd])
        precondition(gesture.end(both, at: 8.66).isEmpty)
        precondition(gesture.begin(both, at: 9).isEmpty)
        precondition(gesture.begin([3: .zero], at: 9.02).isEmpty)
        precondition(gesture.end([3: .zero], at: 9.07).isEmpty)
        precondition(gesture.end(both, at: 9.1).isEmpty)

        let area = DrawingArea(bounds: CGRect(x: 10, y: 20, width: 200, height: 200), aspectRatio: 2)
        precondition(area.rect == CGRect(x: 10, y: 70, width: 200, height: 100))
        guard let corner = area.normalized(CGPoint(x: -90, y: 200)),
              let middle = area.normalized(CGPoint(x: 110, y: 120)) else { fatalError("Missing coordinates") }
        precondition(corner == (0, 1))
        precondition(middle == (0.5, 0.5))
        precondition(DrawingArea(bounds: .zero, aspectRatio: 1).normalized(.zero) == nil)

        print("Trackpad gesture and drawing-area checks passed.")
    }
}
