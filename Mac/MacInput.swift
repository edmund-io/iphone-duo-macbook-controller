import AppKit
import Carbon.HIToolbox
import CoreGraphics
import IOKit.hidsystem

/// Converts a paired phone's input into Quartz events. All calls run on the main thread.
final class MacInput {
    private enum Hold { case drag, pencil, windowPencil }

    // Shared-window strokes require a fresh hit test in desktop coordinates for each sample.
    var windowPencilPoint: ((_ x: Double, _ y: Double, _ revision: UInt64, _ begin: Bool) -> CGPoint?)?
    var windowStrokeEnded: () -> Void = {}

    private let readCursor: () -> CGPoint
    private let post: (CGEvent) -> Void
    private let hardwareFlags: () -> CGEventFlags
    private let shortcutSource = CGEventSource(stateID: .privateState)
    private static let controlArrowFlags: CGEventFlags = [.maskControl, .maskSecondaryFn, .maskNumericPad]
    private static let controlKeySides = CGEventFlags(rawValue: UInt64(NX_DEVICELCTLKEYMASK | NX_DEVICERCTLKEYMASK))
    private let frontApp: () -> (bundle: String, pid: pid_t)?
    private let postToApp: (CGEvent, pid_t) -> Void
    private let now: () -> TimeInterval
    private var mainDisplay: CGRect
    private var displays: [CGRect]
    private var hold: Hold?
    private var lastPoint: CGPoint?
    private var lastMove = -Double.infinity
    private var eventNumber: Int64 = 0
    private var scrollRemainder = CGPoint.zero
    private var scrollAnchor: CGPoint?

    init(mainDisplay: CGRect = CGDisplayBounds(CGMainDisplayID()), displays: [CGRect] = [],
         readCursor: @escaping () -> CGPoint = { CGEvent(source: nil)?.location ?? .zero },
         post: @escaping (CGEvent) -> Void = { $0.post(tap: .cghidEventTap) },
         hardwareFlags: @escaping () -> CGEventFlags = { CGEventSource.flagsState(.hidSystemState) },
         now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         frontApp: @escaping () -> (bundle: String, pid: pid_t)? = {
             guard let app = NSWorkspace.shared.frontmostApplication, let id = app.bundleIdentifier else { return nil }
             return (id, app.processIdentifier)
         },
         postToApp: @escaping (CGEvent, pid_t) -> Void = { $0.postToPid($1) }) {
        self.mainDisplay = mainDisplay
        self.displays = displays.isEmpty ? [mainDisplay] : displays
        self.readCursor = readCursor
        self.post = post
        self.hardwareFlags = hardwareFlags
        self.now = now
        self.frontApp = frontApp
        self.postToApp = postToApp
    }

    var displayAspectRatio: Double { mainDisplay.width / max(mainDisplay.height, 1) }

    func updateDisplays() {
        releaseAll()
        mainDisplay = CGDisplayBounds(CGMainDisplayID())
        displays = NSScreen.screens.compactMap { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            return CGDisplayBounds(CGDirectDisplayID(number.uint32Value))
        }
        if displays.isEmpty { displays = [mainDisplay] }
    }

    // Within a burst, the WindowServer may not have applied the previous event yet.
    // Between gestures, start at the physical mouse's current location.
    private func currentPoint() -> CGPoint {
        if let lastPoint, hold != nil || now() - lastMove < 0.12 { return lastPoint }
        return readCursor()
    }

    private func bounded(_ point: CGPoint) -> CGPoint {
        var nearest = point
        var minDistance = Double.infinity
        for rect in displays {
            let candidate = CGPoint(x: min(max(point.x, rect.minX), max(rect.minX, rect.maxX - 1)),
                                    y: min(max(point.y, rect.minY), max(rect.minY, rect.maxY - 1)))
            let distance = hypot(point.x - candidate.x, point.y - candidate.y)
            if distance < minDistance {
                minDistance = distance
                nearest = candidate
            }
        }
        return nearest
    }

    private func pencilPoint(x: Double, y: Double) -> CGPoint? {
        guard x.isFinite, y.isFinite else { return nil }
        return CGPoint(x: mainDisplay.minX + min(max(x, 0), 1) * max(mainDisplay.width - 1, 0),
                       y: mainDisplay.minY + min(max(y, 0), 1) * max(mainDisplay.height - 1, 0))
    }

    private func mouse(_ type: CGEventType, at point: CGPoint, button: CGMouseButton = .left,
                       count: Int64 = 1, from start: CGPoint? = nil) {
        finishScroll(.cancelled)
        guard let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: button) else { return }
        // A primary button transition inherits the real keyboard, including an
        // intentional Control-click, even while WindowServer processes a shortcut.
        if type == .leftMouseDown || type == .leftMouseUp {
            let shortcutBits = Self.controlArrowFlags.union(Self.controlKeySides)
            event.flags.subtract(shortcutBits)
            event.flags.formUnion(currentKeyboardFlags().intersection(shortcutBits))
        }
        event.setIntegerValueField(.mouseEventNumber, value: eventNumber)
        event.setIntegerValueField(.mouseEventClickState, value: count)
        // Relative-motion consumers use integral deltas. Difference the accumulated
        // positions so a run of subpixel samples still sends the full distance.
        if let start {
            let dx = point.x.rounded(.toNearestOrEven) - start.x.rounded(.toNearestOrEven)
            let dy = point.y.rounded(.toNearestOrEven) - start.y.rounded(.toNearestOrEven)
            event.setIntegerValueField(.mouseEventDeltaX, value: Int64(dx))
            event.setIntegerValueField(.mouseEventDeltaY, value: Int64(dy))
        }
        post(event)
        lastPoint = point
        lastMove = now()
    }

    private func begin(_ newHold: Hold, at point: CGPoint) {
        endHold()
        eventNumber += 1
        mouse(.leftMouseDown, at: point)
        hold = newHold
    }

    private func endHold() {
        guard let previous = hold else { return }
        mouse(.leftMouseUp, at: currentPoint())
        hold = nil
        if previous == .windowPencil { windowStrokeEnded() }
    }

    func releaseWindowPencil() {
        if hold == .windowPencil { endHold() }
    }

    func releaseAll() {
        endHold()
        finishScroll(.cancelled)
        lastPoint = nil
        scrollRemainder = .zero
    }

    func handle(_ action: InputAction) {
        switch action {
        case let .move(dx, dy):
            guard hold != .pencil, hold != .windowPencil, dx.isFinite, dy.isFinite else { return }
            let start = currentPoint()
            let point = bounded(CGPoint(x: start.x + min(max(dx, -65_535), 65_535),
                                        y: start.y + min(max(dy, -65_535), 65_535)))
            mouse(hold == .drag ? .leftMouseDragged : .mouseMoved, at: point, from: start)
        case let .click(count):
            guard (1...2).contains(count) else { return }
            endHold()
            let point = currentPoint()
            eventNumber += 1
            mouse(.leftMouseDown, at: point, count: Int64(count))
            mouse(.leftMouseUp, at: point, count: Int64(count))
        case .rightClick:
            endHold()
            let point = currentPoint()
            eventNumber += 1
            mouse(.rightMouseDown, at: point, button: .right)
            mouse(.rightMouseUp, at: point, button: .right)
        case .dragBegin:
            if hold != .drag { begin(.drag, at: currentPoint()) }
        case .dragEnd:
            if hold == .drag { endHold() }
        case let .scroll(dx, dy, phase):
            scroll(dx: dx, dy: dy, phase: phase)
        case let .pencilDown(x, y):
            guard let point = pencilPoint(x: x, y: y) else { return }
            begin(.pencil, at: point)
        case let .pencilMove(x, y):
            guard hold == .pencil, let point = pencilPoint(x: x, y: y) else { return }
            let start = currentPoint()
            mouse(.leftMouseDragged, at: point, from: start)
        case let .windowPencilDown(revision, x, y):
            endHold()
            guard let point = windowPencilPoint?(x, y, revision, true) else { return }
            begin(.windowPencil, at: point)
        case let .windowPencilMove(revision, x, y):
            guard hold == .windowPencil else { return }
            guard let point = windowPencilPoint?(x, y, revision, false) else {
                releaseWindowPencil()
                return
            }
            mouse(.leftMouseDragged, at: point, from: currentPoint())
        case .pencilUp:
            if hold == .pencil || hold == .windowPencil { endHold() }
        case .releaseAll:
            releaseAll()
        case let .gesture(gesture):
            if hold == nil { navigate(gesture) }
        case let .insertText(text):
            guard !text.isEmpty else { return }
            postKeyboardInput(code: 0, text: text)
        case let .editingKey(key):
            postKeyboardInput(code: key.virtualKey)
        }
    }

    private func postKeyboardInput(code: Int, text: String? = nil) {
        guard let source = shortcutSource,
              let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: false) else { return }
        // The Duo keyboard supplies its own text and has no held Mac modifiers.
        let flags: CGEventFlags = [kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow].contains(code)
            ? [.maskNumericPad, .maskSecondaryFn] : []
        down.flags = flags
        up.flags = flags
        if let text {
            let units = Array(text.utf16)
            down.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            up.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
        }
        post(down)
        post(up)
    }

    private func scroll(dx: Double, dy: Double, phase: ScrollPhase?) {
        guard hold == nil, dx.isFinite, dy.isFinite else { return }
        switch phase {
        case .began:
            finishScroll(.cancelled)
            scrollAnchor = currentPoint()
            scrollRemainder = .zero
            // WebKit can consume the first event just to latch its scroll target.
            // Start with a zero delta, then post all displacement as changed.
            postWheel(x: 0, y: 0, phase: .began)
        case .changed, .ended, .cancelled:
            guard scrollAnchor != nil else { return }
        case nil:
            finishScroll(.cancelled)
        }
        if phase == .cancelled {
            finishScroll(.cancelled)
            return
        }
        let x = scrollRemainder.x + min(max(dx, -65_535), 65_535)
        let y = scrollRemainder.y + min(max(dy, -65_535), 65_535)
        let wheelX = Int32(x.rounded(.toNearestOrEven))
        let wheelY = Int32(y.rounded(.toNearestOrEven))
        scrollRemainder = CGPoint(x: x - Double(wheelX), y: y - Double(wheelY))
        if wheelX != 0 || wheelY != 0 {
            postWheel(x: wheelX, y: wheelY, phase: phase == nil ? nil : .changed)
        }
        if phase == .ended { finishScroll(.ended) }
    }

    private func postWheel(x: Int32, y: Int32, phase: CGScrollPhase?) {
        guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                  wheel1: y, wheel2: x, wheel3: 0) else { return }
        if let phase, let scrollAnchor {
            event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue))
            event.location = scrollAnchor
        }
        post(event)
    }

    private func finishScroll(_ phase: CGScrollPhase) {
        guard scrollAnchor != nil else { return }
        postWheel(x: 0, y: 0, phase: phase)
        scrollAnchor = nil
        scrollRemainder = .zero
    }

    private func navigate(_ gesture: NavigationGesture) {
        finishScroll(.cancelled)
        let arrow: Int
        switch gesture {
        case .spaceLeft: arrow = kVK_LeftArrow
        case .spaceRight: arrow = kVK_RightArrow
        case .missionControl: arrow = kVK_UpArrow
        case .appExpose: arrow = kVK_DownArrow
        case .back, .forward, .zoomIn, .zoomOut:
            guard let app = frontApp() else { return }
            let browser = app.bundle == "com.apple.Safari" || app.bundle == "com.google.Chrome"
            let character: UnicodeScalar
            switch gesture {
            case .back where browser: character = "["
            case .forward where browser: character = "]"
            case .zoomIn where browser || app.bundle == "com.apple.Preview": character = "+"
            case .zoomOut where browser || app.bundle == "com.apple.Preview": character = "-"
            default: return
            }
            let layout = TISCopyCurrentKeyboardLayoutInputSource().takeRetainedValue()
            guard let key = Self.commandKey(character, layout: layout) else { return }
            sendKey(key.code, flags: key.flags, appPID: app.pid)
            return
        }
        // macOS labels physical arrows as function/numeric-pad keys. Dock's
        // Control-arrow shortcuts use those flags even though no Fn press is needed.
        sendKey(CGKeyCode(arrow), flags: Self.controlArrowFlags)
    }

    // Key equivalents use the Command layer of the active layout, which may differ
    // from its typing layer (for example, Dvorak – QWERTY ⌘).
    static func commandKey(_ character: UnicodeScalar, layout: TISInputSource) -> (code: CGKeyCode, flags: CGEventFlags)? {
        guard let raw = TISGetInputSourceProperty(layout, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue()
        guard let bytes = CFDataGetBytePtr(data) else { return nil }
        let modifiers: [(Int, CGEventFlags)] = [
            (cmdKey, .maskCommand),
            (cmdKey | shiftKey, [.maskCommand, .maskShift]),
            (cmdKey | optionKey, [.maskCommand, .maskAlternate]),
            (cmdKey | optionKey | shiftKey, [.maskCommand, .maskAlternate, .maskShift])
        ]
        let keyboardType = UInt32(LMGetKbdType())
        let printableKeys = Array(0...kVK_ANSI_Grave) + [kVK_JIS_Yen, kVK_JIS_Underscore]
        return bytes.withMemoryRebound(to: UCKeyboardLayout.self, capacity: 1) { keyboard in
            func symbol(_ code: Int, _ flags: Int) -> UInt32? {
                var deadKey: UInt32 = 0
                var length = 0
                var result: UniChar = 0
                let status = UCKeyTranslate(keyboard, UInt16(code), UInt16(kUCKeyActionDown),
                                            UInt32(flags >> 8), keyboardType,
                                            UInt32(kUCKeyTranslateNoDeadKeysMask), &deadKey, 1, &length, &result)
                return status == noErr && length == 1 ? UInt32(result) : nil
            }
            for (carbonFlags, flags) in modifiers {
                // Printable ANSI/ISO/JIS keys. Keypad +/- have different menu semantics.
                for code in printableKeys {
                    let output = symbol(code, carbonFlags)
                    if output == character.value { return (CGKeyCode(code), flags) }
                    // On the shared =/+ key, Preview's Zoom In command expects Command-=.
                    if character == "+", carbonFlags == cmdKey, output == 0x3D, symbol(code, shiftKey) == character.value {
                        return (CGKeyCode(code), .maskCommand)
                    }
                }
            }
            return nil
        }
    }

    private func currentKeyboardFlags() -> CGEventFlags {
        var held = hardwareFlags()
        // Older receivers posted Control + Fn + numeric pad on the final arrow
        // event. That exact combination can linger even in the HID state table.
        // A physical left/right Control has its own side bit.
        if held.isSuperset(of: Self.controlArrowFlags) && held.isDisjoint(with: Self.controlKeySides) {
            held.subtract(Self.controlArrowFlags)
        }
        return held
    }

    private func sendKey(_ code: CGKeyCode, flags: CGEventFlags, appPID: pid_t? = nil) {
        let source = appPID == nil ? shortcutSource : nil
        guard appPID != nil || source != nil,
              let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false) else { return }
        // A global Control-arrow must end with a real modifier transition. Leaving
        // Control on the last event can turn the next primary click into a context click.
        let held = appPID == nil ? currentKeyboardFlags() : []
        down.flags = flags.union(held.intersection(Self.controlKeySides))
        up.flags = appPID == nil && held.contains(.maskControl) ? held : down.flags
        let modifiers: [(CGEventFlags, Int)] = [(.maskControl, kVK_Control), (.maskCommand, kVK_Command),
                                                (.maskShift, kVK_Shift), (.maskAlternate, kVK_Option)]
        var presses: [CGEvent] = []
        var releases: [CGEvent] = []
        var active = held
        for (flag, key) in modifiers where flags.contains(flag) && !held.contains(flag) {
            guard let press = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(key), keyDown: true),
                  let release = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(key), keyDown: false) else { return }
            release.type = .flagsChanged
            release.flags = active
            active.insert(flag)
            press.type = .flagsChanged
            press.flags = active
            presses.append(press)
            releases.append(release)
        }
        for event in presses + [down, up] + releases.reversed() {
            if let appPID { postToApp(event, appPID) }
            else { post(event) }
        }
    }

    func media(_ key: MediaKey) {
        finishScroll(.cancelled)
        let code: Int32
        switch key {
        case .playPause: code = NX_KEYTYPE_PLAY
        case .previous: code = NX_KEYTYPE_PREVIOUS
        case .next: code = NX_KEYTYPE_NEXT
        case .volumeDown: code = NX_KEYTYPE_SOUND_DOWN
        case .volumeUp: code = NX_KEYTYPE_SOUND_UP
        case .mute: code = NX_KEYTYPE_MUTE
        }

        // An auxiliary-control event encodes its key code in the high word and
        // its transition (NX_KEYDOWN / NX_KEYUP) in the next eight bits.
        for transition in [NX_KEYDOWN, NX_KEYUP] {
            let flags = UInt(transition) << 8
            let data = Int(code) << 16 | Int(flags)
            if let event = NSEvent.otherEvent(with: .systemDefined, location: .zero,
                                              modifierFlags: NSEvent.ModifierFlags(rawValue: flags),
                                              timestamp: now(), windowNumber: 0, context: nil,
                                              subtype: Int16(NX_SUBTYPE_AUX_CONTROL_BUTTONS),
                                              data1: data, data2: -1)?.cgEvent {
                post(event)
            }
        }
    }
}

private extension EditingKey {
    var virtualKey: Int {
        switch self {
        case .backspace: kVK_Delete
        case .returnKey: kVK_Return
        case .tab: kVK_Tab
        case .escape: kVK_Escape
        case .left: kVK_LeftArrow
        case .right: kVK_RightArrow
        case .up: kVK_UpArrow
        case .down: kVK_DownArrow
        }
    }
}
