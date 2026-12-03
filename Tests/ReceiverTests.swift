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
        motionChecks()
        navigationChecks()
        keyboardChecks()
        windowPencilChecks()
        print("Receiver input, keyboard, navigation, media key, and shortcut catalog checks passed.")
    }

    @MainActor
    static func keyboardChecks() {
        var events: [CGEvent] = []
        let input = MacInput(post: { events.append($0) }, hardwareFlags: { [.maskCommand, .maskControl] })
        let text = "e\u{301} • 你好 👩🏾‍🚀"
        input.handle(.insertText(""))
        input.handle(.click(count: 1))
        input.handle(.insertText(text))
        input.handle(.editingKey(.tab))
        input.handle(.insertText("next"))
        precondition(events.map(\.type) == [.leftMouseDown, .leftMouseUp, .keyDown, .keyUp, .keyDown, .keyUp, .keyDown, .keyUp])
        precondition(events.dropFirst(2).allSatisfy { $0.flags.isEmpty })
        precondition(events[4].getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_Tab))
        let committed = NSEvent(cgEvent: events[2])!
        precondition(committed.characters == text)
        precondition(NSEvent(cgEvent: events[6])?.characters == "next")

        // Exercise native text insertion/selection without sending keys to the user's desktop.
        NSApplication.shared.setActivationPolicy(.prohibited)
        let editor = NSTextView(frame: CGRect(x: 0, y: 0, width: 300, height: 100))
        editor.string = "one two"
        editor.setSelectedRange(NSRange(location: 4, length: 3))
        editor.keyDown(with: committed)
        precondition(editor.string == "one " + text)

        events.removeAll()
        let expected: [(EditingKey, Int)] = [
            (.backspace, kVK_Delete), (.returnKey, kVK_Return), (.tab, kVK_Tab), (.escape, kVK_Escape),
            (.left, kVK_LeftArrow), (.right, kVK_RightArrow), (.up, kVK_UpArrow), (.down, kVK_DownArrow),
            (.backspace, kVK_Delete), (.backspace, kVK_Delete)
        ]
        for (key, code) in expected {
            input.handle(.editingKey(key))
            precondition(events.map(\.type) == [.keyDown, .keyUp])
            precondition(events.allSatisfy { $0.getIntegerValueField(.keyboardEventKeycode) == Int64(code)
                && $0.flags.isDisjoint(with: [.maskControl, .maskAlternate, .maskCommand, .maskShift]) })
            events.removeAll()
        }
    }

    static func windowPencilChecks() {
        var events: [CGEvent] = []
        let input = MacInput(post: { events.append($0) })
        var available = true
        var lifts = 0
        input.windowPencilPoint = { x, y, revision, _ in
            guard available, revision == 7 else { return nil }
            return CGPoint(x: -800 + x * 600, y: 150 + y * 300)
        }
        input.windowStrokeEnded = { lifts += 1 }
        input.handle(.windowPencilDown(revision: 6, x: 0.5, y: 0.5))
        precondition(events.isEmpty)
        input.handle(.windowPencilDown(revision: 7, x: 0.5, y: 0.5))
        input.handle(.move(dx: 10, dy: 10))
        input.handle(.pencilMove(x: 1, y: 1))
        input.handle(.windowPencilMove(revision: 7, x: 1, y: 0))
        // Another window covers the tip. Release at the last accepted point.
        available = false
        input.handle(.windowPencilMove(revision: 7, x: 0.2, y: 0.1))
        available = true
        input.handle(.windowPencilMove(revision: 7, x: 0.2, y: 0.1))
        input.handle(.pencilUp)
        precondition(events.map(\.type) == [.leftMouseDown, .leftMouseDragged, .leftMouseUp])
        precondition(events.map(\.location) == [CGPoint(x: -500, y: 300), CGPoint(x: -200, y: 150), CGPoint(x: -200, y: 150)])
        input.handle(.windowPencilDown(revision: 7, x: 0, y: 1))
        input.releaseWindowPencil()
        input.releaseAll()
        precondition(lifts == 2 && events.suffix(2).map(\.type) == [.leftMouseDown, .leftMouseUp])
    }

    static func motionChecks() {
        var cursor = CGPoint(x: 25, y: 20)
        var events = [CGEvent]()
        let input = MacInput(readCursor: { cursor }, post: { events.append($0) }, now: { 0 })
        for _ in 0..<8 { input.handle(.move(dx: 0.25, dy: -0.25)) }
        precondition(events.last?.location == CGPoint(x: 27, y: 18))
        precondition(events.reduce(0) { $0 + $1.getIntegerValueField(.mouseEventDeltaX) } == 2)
        precondition(events.reduce(0) { $0 + $1.getIntegerValueField(.mouseEventDeltaY) } == -2)

        input.releaseAll()
        events.removeAll()
        let start = cursor
        input.handle(.scroll(dx: 0, dy: 0, phase: .began))
        cursor = CGPoint(x: 100, y: 80)
        for _ in 0..<8 { input.handle(.scroll(dx: 0.25, dy: -0.25, phase: .changed)) }
        input.handle(.scroll(dx: 0, dy: 0, phase: .ended))
        let wheel = events.compactMap(NSEvent.init(cgEvent:))
        precondition(wheel.count == events.count && wheel.count == 4)
        precondition(wheel.map(\.phase) == [.began, .changed, .changed, .ended])
        precondition(wheel.allSatisfy { $0.hasPreciseScrollingDeltas && $0.momentumPhase.isEmpty })
        precondition(wheel.reduce(0) { $0 + $1.scrollingDeltaX } == 2)
        precondition(wheel.reduce(0) { $0 + $1.scrollingDeltaY } == -2)
        precondition(events.allSatisfy { $0.location == start })

        events.removeAll()
        input.handle(.scroll(dx: 0, dy: 4, phase: .began))
        input.handle(.scroll(dx: 0, dy: 1, phase: .ended))
        let singleFrameScroll = events.compactMap(NSEvent.init(cgEvent:))
        precondition(singleFrameScroll.map(\.phase) == [.began, .changed, .changed, .ended])
        precondition(singleFrameScroll.map(\.scrollingDeltaY) == [0, 4, 1, 0])

        events.removeAll()
        input.handle(.scroll(dx: 0, dy: 0.4, phase: .began))
        input.handle(.scroll(dx: 0, dy: 0, phase: .began))
        input.handle(.move(dx: 1, dy: 0))
        input.handle(.scroll(dx: 0, dy: 5, phase: .changed))
        precondition(events.map(\.type) == [.scrollWheel, .scrollWheel, .scrollWheel, .scrollWheel, .mouseMoved])
        precondition(events.prefix(4).compactMap { NSEvent(cgEvent: $0)?.phase } == [.began, .cancelled, .began, .cancelled])
        events.removeAll()
        input.handle(.scroll(dx: 0, dy: 0.4, phase: .began))
        input.releaseAll()
        input.releaseAll()
        input.handle(.scroll(dx: 0, dy: 0, phase: .ended))
        precondition(events.compactMap { NSEvent(cgEvent: $0)?.phase } == [.began, .cancelled])
    }

    static func navigationChecks() {
        var system = [CGEvent]()
        var app = [CGEvent]()
        var bundle = "com.apple.TextEdit"
        var held: CGEventFlags = []
        let pid: pid_t = 4242
        let input = MacInput(readCursor: { .zero }, post: { system.append($0) }, hardwareFlags: { held },
                             frontApp: { (bundle, pid) }, postToApp: { event, recipient in
                                 precondition(recipient == pid)
                                 app.append(event)
                             })
        for (gesture, code) in [(NavigationGesture.spaceLeft, kVK_LeftArrow), (.spaceRight, kVK_RightArrow),
                                (.missionControl, kVK_UpArrow), (.appExpose, kVK_DownArrow)] {
            system.removeAll()
            input.handle(.gesture(gesture))
            input.handle(.click(count: 1))
            precondition(system.map(\.type) == [.flagsChanged, .keyDown, .keyUp, .flagsChanged, .leftMouseDown, .leftMouseUp])
            let chord = system.prefix(4)
            precondition(chord.map { $0.getIntegerValueField(.keyboardEventKeycode) } == [kVK_Control, code, code, kVK_Control].map(Int64.init))
            let arrowFlags: CGEventFlags = [.maskControl, .maskSecondaryFn, .maskNumericPad]
            precondition(chord.map(\.flags) == [.maskControl, arrowFlags, arrowFlags, []])
            let shortcutSources = Set(chord.map { $0.getIntegerValueField(.eventSourceStateID) })
            precondition(shortcutSources.count == 1 && !shortcutSources.contains(Int64(CGEventSourceStateID.combinedSessionState.rawValue)))
            precondition(system.suffix(2).allSatisfy { !$0.flags.contains(.maskControl) })
        }
        // A physically held modifier belongs to the Mac's keyboard. The shortcut
        // only releases its own keys, and the next click can still be modified.
        system.removeAll()
        held = [.maskShift]
        input.handle(.gesture(.spaceRight))
        input.handle(.click(count: 1))
        precondition(!system[1].flags.contains(.maskShift))
        precondition(system[3].type == .flagsChanged && system[3].flags == [.maskShift])
        precondition(system.suffix(2).allSatisfy { !$0.flags.contains(.maskControl) })
        system.removeAll()
        held = [.maskControl, CGEventFlags(rawValue: UInt64(NX_DEVICERCTLKEYMASK))]
        input.handle(.gesture(.spaceLeft))
        input.handle(.click(count: 1))
        precondition(system.map(\.type) == [.keyDown, .keyUp, .leftMouseDown, .leftMouseUp])
        precondition(system.allSatisfy { $0.flags.isSuperset(of: held) })
        // A 0.7.4 receiver can leave this residue even across a process restart.
        system.removeAll()
        held = [.maskControl, .maskSecondaryFn, .maskNumericPad]
        input.handle(.click(count: 1))
        input.handle(.gesture(.spaceRight))
        input.handle(.click(count: 2))
        input.handle(.rightClick)
        precondition(system.map(\.type) == [.leftMouseDown, .leftMouseUp, .flagsChanged, .keyDown, .keyUp,
                                            .flagsChanged, .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp])
        precondition([0, 1, 5, 6, 7].allSatisfy { system[$0].flags.isDisjoint(with: held) })
        precondition(system[6].getIntegerValueField(.mouseEventClickState) == 2)
        held = []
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
