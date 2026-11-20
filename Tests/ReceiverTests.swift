import AppKit
import CoreGraphics

@main
enum ReceiverTests {
    static func main() {
        var events = [CGEvent]()
        var time: TimeInterval = 0
        var cursor = CGPoint(x: 20, y: 30)
        let main = CGRect(x: 0, y: 0, width: 200, height: 100)
        let left = CGRect(x: -100, y: 0, width: 100, height: 100)
        let input = MacInput(mainDisplay: main, displays: [main, left],
                             readCursor: { cursor }, post: { events.append($0) }, now: { time })

        input.handle(.move(dx: 10, dy: -8))
        input.handle(.move(dx: 3, dy: 1))
        precondition(events.map(\.location) == [CGPoint(x: 30, y: 22), CGPoint(x: 33, y: 23)])
        cursor = CGPoint(x: 2, y: 2)
        time += 1
        input.handle(.move(dx: -5, dy: -100))
        precondition(events.last?.location == CGPoint(x: -3, y: 0))

        events.removeAll()
        input.handle(.click(count: 1))
        input.handle(.click(count: 2))
        input.handle(.rightClick)
        precondition(events.map(\.type) == [.leftMouseDown, .leftMouseUp, .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp])
        precondition(events.map { $0.getIntegerValueField(.mouseEventClickState) } == [1, 1, 2, 2, 1, 1])

        events.removeAll()
        input.handle(.dragBegin)
        input.handle(.dragBegin)
        input.handle(.move(dx: 5, dy: 8))
        input.handle(.releaseAll)
        input.handle(.dragEnd)
        precondition(events.map(\.type) == [.leftMouseDown, .leftMouseDragged, .leftMouseUp])
        precondition(events.last?.location == CGPoint(x: 2, y: 8))
        precondition(Set(events.map { $0.getIntegerValueField(.mouseEventNumber) }).count == 1)

        events.removeAll()
        input.handle(.pencilDown(x: 0, y: 0))
        input.handle(.move(dx: 100, dy: 100))
        input.handle(.dragEnd)
        input.handle(.pencilMove(x: 4, y: 1))
        input.handle(.pencilUp)
        input.handle(.pencilMove(x: 0.5, y: 0.5))
        precondition(events.map(\.type) == [.leftMouseDown, .leftMouseDragged, .leftMouseUp])
        precondition(events.map(\.location) == [.zero, CGPoint(x: 199, y: 99), CGPoint(x: 199, y: 99)])
        precondition(input.displayAspectRatio == 2)

        events.removeAll()
        input.handle(.scroll(dx: -0.4, dy: 0.4))
        input.handle(.scroll(dx: -0.7, dy: 1.7))
        precondition(events.map(\.type) == [.scrollWheel])
        precondition(events[0].getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == 2)
        precondition(events[0].getIntegerValueField(.scrollWheelEventPointDeltaAxis2) == -1)

        events.removeAll()
        for key in MediaKey.allCases { input.media(key) }
        precondition(events.count == MediaKey.allCases.count * 2)
        let playEvents = events.prefix(2).compactMap { NSEvent(cgEvent: $0) }
        precondition(playEvents.map(\.data1) == [0x100a00, 0x100b00])

        let id = "5D4C50CB-CB91-43DC-B983-C6E94CA6E9B6"
        let second = "BB4F6F80-421F-4E2F-82C5-910964EC3256"
        let shortcuts = ShortcutCatalog.parse("""
        Name (with parentheses) (\(id.lowercased()))
        Name (with parentheses) (\(second))
        A duplicate id (\(id))
        Malformed (hello)
        """)
        precondition(shortcuts.count == 2)
        precondition(ShortcutCatalog.select(id: id, from: shortcuts)?.name == "Name (with parentheses)")
        precondition(ShortcutCatalog.select(id: "Name (with parentheses)", from: shortcuts) == nil)
        precondition(ShortcutCatalog.select(id: "--help", from: shortcuts) == nil)
        print("Receiver input, media key, and shortcut catalog checks passed.")
    }
}
