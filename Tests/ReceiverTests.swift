import AppKit
import Carbon.HIToolbox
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
        navigationChecks()
        print("Receiver input, navigation, media key, and shortcut catalog checks passed.")
    }

    static func navigationChecks() {
        var system = [CGEvent]()
        var app = [CGEvent]()
        var bundle = "com.apple.TextEdit"
        let pid: pid_t = 4242
        let input = MacInput(readCursor: { .zero }, post: { system.append($0) },
                             frontApp: { (bundle, pid) }, postToApp: { event, recipient in
                                 precondition(recipient == pid)
                                 app.append(event)
                             })
        for (gesture, code) in [(NavigationGesture.spaceLeft, kVK_LeftArrow), (.spaceRight, kVK_RightArrow),
                                (.missionControl, kVK_UpArrow), (.appExpose, kVK_DownArrow)] {
            system.removeAll()
            input.handle(.gesture(gesture))
            precondition(system.map(\.type) == [.keyDown, .keyUp])
            precondition(system.allSatisfy {
                $0.flags == [.maskControl, .maskSecondaryFn, .maskNumericPad] && $0.getIntegerValueField(.keyboardEventKeycode) == code
            })
        }
        system.removeAll()
        let appGestures: [(NavigationGesture, UnicodeScalar)] = [(.back, "["), (.forward, "]"), (.zoomIn, "+"), (.zoomOut, "-")]
        let layout = TISCopyCurrentKeyboardLayoutInputSource().takeRetainedValue()
        for id in ["com.apple.TextEdit", "com.apple.Preview", "com.apple.Safari", "com.google.Chrome"] {
            bundle = id
            for (gesture, character) in appGestures {
                app.removeAll()
                input.handle(.gesture(gesture))
                let browser = id == "com.apple.Safari" || id == "com.google.Chrome"
                let previewZoom = id == "com.apple.Preview" && (gesture == .zoomIn || gesture == .zoomOut)
                if (browser || previewZoom), let key = MacInput.commandKey(character, layout: layout) {
                    let keys = app.filter { $0.type != .flagsChanged }
                    precondition(keys.map(\.type) == [.keyDown, .keyUp])
                    precondition(keys.allSatisfy { $0.flags == key.flags && $0.getIntegerValueField(.keyboardEventKeycode) == key.code })
                    let modifiers = app.filter { $0.type == .flagsChanged }
                    precondition(modifiers.count >= 2 && modifiers.count.isMultiple(of: 2))
                    let half = modifiers.count / 2
                    precondition(modifiers[half - 1].flags == key.flags && modifiers.last?.flags.isEmpty == true)
                    let codes = modifiers.map { $0.getIntegerValueField(.keyboardEventKeycode) }
                    precondition(codes.prefix(half).elementsEqual(codes.suffix(half).reversed()))
                } else { precondition(app.isEmpty) }
                precondition(system.isEmpty)
            }
        }
        for hold in [InputAction.dragBegin, .pencilDown(x: 0.5, y: 0.5)] {
            input.handle(hold)
            system.removeAll()
            app.removeAll()
            for gesture in NavigationGesture.allCases { input.handle(.gesture(gesture)) }
            precondition(system.isEmpty && app.isEmpty)
            input.handle(.releaseAll)
            precondition(system.map(\.type) == [.leftMouseUp])
        }

        // These installed layouts can be inspected without changing the user's input source.
        func key(_ character: UnicodeScalar, _ id: String) -> (code: CGKeyCode, flags: CGEventFlags) {
            let query = [kTISPropertyInputSourceID!: id] as CFDictionary
            let layouts = TISCreateInputSourceList(query, true).takeRetainedValue() as! [TISInputSource]
            return MacInput.commandKey(character, layout: layouts[0])!
        }
        let usBracket = key("[", "com.apple.keylayout.US")
        precondition(usBracket.code == kVK_ANSI_LeftBracket && usBracket.flags == .maskCommand)
        let usZoom = key("+", "com.apple.keylayout.US")
        precondition(usZoom.code == kVK_ANSI_Equal && usZoom.flags == .maskCommand)
        let germanBracket = key("[", "com.apple.keylayout.German")
        precondition(germanBracket.code == kVK_ANSI_5 && germanBracket.flags == [.maskCommand, .maskAlternate])
    }
}
