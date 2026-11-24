// Opt-in macOS integration test. Requires a GUI session and preauthorized
// Screen Recording and Accessibility access for the invoking terminal.
// All captured content and PID-targeted mouse events belong to this fixture.
import AppKit
import ScreenCaptureKit

@MainActor
private final class WindowFixture {
    let canvas = WindowCanvas()
    let window = NSWindow(contentRect: CGRect(x: 150, y: 140, width: 420, height: 300),
                          styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    let cover = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
    private var frame: CanvasVideoFrame?
    private var heldReleases = 0
    private var stopReason: String?
    private var submitted: WindowCanvas.EncodeSample?
    private var encoding = false
    private var posted: [CGEventType] = []
    private var mouseReceived = 0
    private lazy var input = MacInput(post: { event in
        self.posted.append(event.type)
        event.setIntegerValueField(.eventSourceUserData, value: 0x44554f)
        // PID-directed events do not go through the WindowServer's global hit
        // routing. Explicitly identify the receiving fixture window.
        event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(self.window.windowNumber))
        event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(self.window.windowNumber))
        event.postToPid(getpid())
    })

    func run() async throws {
        precondition(CGPreflightScreenCaptureAccess() && CGPreflightPostEventAccess(),
                     "The opt-in test requires Screen Recording and Accessibility access.")
        window.title = "Controller test document"
        window.isReleasedWhenClosed = false
        cover.isReleasedWhenClosed = false
        window.contentView = TestDocument(frame: window.contentView!.bounds)
        window.orderFrontRegardless()
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
            if event.cgEvent?.getIntegerValueField(.eventSourceUserData) == 0x44554f {
                self.mouseReceived += 1
            }
            return event
        }
        defer { if let monitor { NSEvent.removeMonitor(monitor) } }
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let selected = content.windows.first { Int($0.windowID) == window.windowNumber }!
        input.windowPencilPoint = { x, y, revision, begin in
            self.canvas.point(x: x, y: y, revision: revision, begin: begin)
        }
        input.windowStrokeEnded = { self.canvas.endStroke() }
        canvas.onStop = { self.stopReason = $0 }
        canvas.onRelease = {
            self.heldReleases += 1
            self.input.releaseWindowPencil()
        }
        canvas.onSample = { self.submitted = $0; self.pump() }
        canvas.shareSelectedWindow(SCContentFilter(desktopIndependentWindow: selected))
        try await wait { self.frame != nil }
        let first = frame!
        precondition(first.packet() != nil)
        for (x, y) in [(0.1, 0.1), (0.9, 0.1), (0.5, 0.5), (0.1, 0.9), (0.9, 0.9)] {
            guard let point = canvas.point(x: x, y: y, revision: first.revision, begin: true) else {
                fatalError("Visible document target refused at \(x), \(y).")
            }
            precondition(abs(point.x - (selected.frame.minX + x * (selected.frame.width - 1))) < 1)
            precondition(abs(point.y - (selected.frame.minY + y * (selected.frame.height - 1))) < 1)
            canvas.endStroke()
        }
        input.handle(.windowPencilDown(revision: first.revision, x: 0.5, y: 0.5))
        try await wait { self.mouseReceived > 0 }
        input.handle(.windowPencilMove(revision: first.revision, x: 0.53, y: 0.53))
        let mid = CGPoint(x: selected.frame.minX + 0.53 * (selected.frame.width - 1),
                          y: selected.frame.minY + 0.53 * (selected.frame.height - 1))
        cover.setFrame(CGRect(x: mid.x - 25, y: CGDisplayBounds(CGMainDisplayID()).height - mid.y - 25,
                              width: 50, height: 50), display: true)
        cover.level = .floating
        cover.orderFrontRegardless()
        try await wait { self.heldReleases == 1 }
        let before = posted.count
        input.handle(.windowPencilDown(revision: first.revision, x: 0.53, y: 0.53))
        precondition(posted.count == before)
        cover.orderOut(nil)
        window.orderFrontRegardless()
        try await wait {
            NSWindow.windowNumber(at: NSPoint(x: mid.x, y: CGDisplayBounds(CGMainDisplayID()).height - mid.y),
                                  belowWindowWithWindowNumber: 0) == self.window.windowNumber
        }
        input.handle(.windowPencilDown(revision: first.revision, x: 0.5, y: 0.5))
        window.setFrameOrigin(NSPoint(x: window.frame.minX + 42, y: window.frame.minY + 33))
        try await wait { self.heldReleases == 2 && (self.frame?.revision ?? 0) > first.revision }
        precondition(canvas.point(x: 0.5, y: 0.5, revision: first.revision, begin: true) == nil)
        let moved = frame!
        input.handle(.windowPencilDown(revision: moved.revision, x: 0.5, y: 0.5))

        // Deliberately larger than the 1600-pixel encoder cap at any backing scale.
        let oversizedWidth = ceil(1800 / window.backingScaleFactor)
        window.setContentSize(NSSize(width: oversizedWidth, height: 265))
        let targetAspect = window.frame.width / window.frame.height
        // During a resize the compositor may supply intermediate complete frames
        // before the final backing surface arrives.
        try await wait {
            guard self.heldReleases == 3, let frame = self.frame,
                  frame.revision > moved.revision, frame.width == 1600 else { return false }
            return abs(Double(frame.width) / Double(frame.height) - targetAspect) < 0.025
        }
        let resized = frame!
        let decoded = CanvasDecoder().image(for: resized)!
        // Both distant edge markers must survive ScreenCaptureKit downsampling.
        for (fraction, red) in [(0.04, true), (0.96, false)] {
            let area = CGRect(x: Int(Double(decoded.width) * fraction), y: decoded.height / 2, width: 1, height: 1)
            let pixel = NSBitmapImageRep(cgImage: decoded.cropping(to: area)!).colorAt(x: 0, y: 0)!.usingColorSpace(.sRGB)!
            precondition(red ? pixel.redComponent > pixel.blueComponent + 0.4 : pixel.blueComponent > pixel.redComponent + 0.4)
        }
        input.handle(.windowPencilDown(revision: resized.revision, x: 0.25, y: 0.5))
        try await wait { self.posted.last == .leftMouseDown }
        window.close()
        try await wait { self.stopReason != nil && self.heldReleases == 4 }
        let count = posted.count
        input.handle(.windowPencilDown(revision: resized.revision, x: 0.25, y: 0.5))
        precondition(posted.count == count && posted.last == .leftMouseUp)
        precondition(posted.filter { $0 == .leftMouseDown }.count == posted.filter { $0 == .leftMouseUp }.count)
        print("Window capture passed: five targets, Retina scaling, real mouse delivery, stationary occlusion, move, oversized resize, close, and stale-frame rejection.")
    }

    private func pump() {
        guard !encoding, let submit = submitted else { return }
        submitted = nil
        encoding = true
        submit { next in
            DispatchQueue.main.async {
                if let next { self.frame = next }
                self.encoding = false
                self.pump()
            }
        }
    }

    private func wait(_ condition: () -> Bool, line: Int = #line) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(4)
        while !condition() && clock.now < deadline { try await Task.sleep(for: .milliseconds(25)) }
        precondition(condition(), "Timed out at line \(line); frame \(String(describing: frame?.revision)), minimum \(canvas.minimumRevision), releases \(heldReleases), events \(posted.map(\.rawValue))")
    }
}

private final class TestDocument: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.red.setFill()
        bounds.fill()
        NSColor.blue.setFill()
        NSRect(x: bounds.midX, y: bounds.minY, width: bounds.width / 2, height: bounds.height).fill()
    }
}

@main
private enum WindowCanvasIntegration {
    @MainActor static func main() {
        let app = NSApplication.shared
        _ = app.setActivationPolicy(.accessory)
        let fixture = WindowFixture()
        Task { @MainActor in
            do { try await fixture.run(); exit(0) }
            catch { fatalError(error.localizedDescription) }
        }
        app.run()
    }
}
