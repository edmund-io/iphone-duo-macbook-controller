import AppKit
import CoreMedia
import ScreenCaptureKit

/// Only the window chosen in the system picker is ever passed to a capture stream.
/// Application state and Quartz input are managed on the main queue.
final class WindowCanvas: NSObject, SCContentSharingPickerObserver, SCStreamDelegate, SCStreamOutput {
    typealias EncodeSample = (@escaping (CanvasVideoFrame?) -> Void) -> Void
    var onSample: (@escaping EncodeSample) -> Void = { _ in }
    var onWindowSelected: () -> Void = {}
    var onStatus: (String, Bool) -> Void = { _, _ in }
    var onRelease: () -> Void = {}
    var onStop: (String) -> Void = { _ in }
    private(set) var minimumRevision: UInt64 = 1

    private let captureQueue = DispatchQueue(label: "io.edmund.iphone-duo-macbook-controller.canvas.capture", qos: .userInitiated)
    private lazy var mailbox = CanvasCaptureMailbox { [weak self] stream, output, changed in
        self?.receive(stream, output: output, intermediateChange: changed)
    }
    private var pickerActive = false
    private var picking = false
    private var activeStream: SCStream?
    private var windowID: CGWindowID?
    private var encoder: CanvasEncoder?
    private var geometry: CanvasCaptureGeometry?
    private var heldPoint: CGPoint?
    private var watch: DispatchSourceTimer?
    private var lastStatus: String?
    private var lastClear = false

    func chooseWindow() {
        if picking { return }
        // A new picker session revokes the previous selection immediately.
        stop()
        let picker = SCContentSharingPicker.shared
        var configuration = SCContentSharingPickerConfiguration()
        configuration.allowedPickerModes = [.singleWindow]
        configuration.excludedBundleIDs = Bundle.main.bundleIdentifier.map { [$0] } ?? []
        configuration.allowsChangingSelectedContent = true
        picker.defaultConfiguration = configuration
        picker.maximumStreamCount = 1
        picker.add(self)
        picker.isActive = true
        pickerActive = true
        picking = true
        status("Choose a window in the Mac sharing picker.", clear: true)
        picker.present(using: .window)
    }

    func stop() {
        if pickerActive {
            let picker = SCContentSharingPicker.shared
            picker.remove(self)
            picker.isActive = false
        }
        pickerActive = false
        picking = false
        tearDownStream()
        lastStatus = nil
    }

    private func tearDownStream() {
        minimumRevision &+= 1
        interruptStroke()
        geometry = nil
        windowID = nil
        encoder?.stop()
        encoder = nil
        watch?.cancel()
        watch = nil
        mailbox.select(nil)
        let old = activeStream
        activeStream = nil
        old?.stopCapture { _ in }
    }

    private func finish(_ reason: String) {
        stop()
        onStop(reason)
    }

    private func status(_ message: String, clear: Bool, repeatForNewStroke: Bool = false) {
        if repeatForNewStroke || lastStatus != message || clear != lastClear {
            lastStatus = message
            lastClear = clear
            onStatus(message, clear)
        }
    }

    func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.pickerActive,
                  stream.map({ $0 === self.activeStream }) ?? self.picking else { return }
            self.picking = false
            self.shareSelectedWindow(filter)
        }
    }

    func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.pickerActive else { return }
            if stream == nil && self.picking { self.finish("Window selection was canceled.") }
        }
    }

    func contentSharingPickerStartDidFailWithError(_ error: Error) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.picking else { return }
            self.finish("Couldn’t open the Mac sharing picker: " + error.localizedDescription)
        }
    }

    func shareSelectedWindow(_ filter: SCContentFilter) {
        guard filter.style == .window, filter.includedWindows.count == 1,
              let window = filter.includedWindows.first else {
            finish("Choose a single Mac window to share."); return
        }
        tearDownStream()
        let configuration = SCStreamConfiguration()
        // A square surface accommodates either orientation after the user resizes
        // the window. Only its actual content rectangle is encoded or sent.
        configuration.width = 1600
        configuration.height = 1600
        configuration.scalesToFit = false
        configuration.preservesAspectRatio = true
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        configuration.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        // Leave a capture surface free while the mailbox, the sender's newest
        // pending frame and the encoder can each hold one.
        configuration.queueDepth = 4
        configuration.showsCursor = false
        configuration.showMouseClicks = false
        configuration.capturesAudio = false
        configuration.captureMicrophone = false
        configuration.includeChildWindows = false
        configuration.ignoreShadowsSingleWindow = true
        configuration.streamName = "iPhone Duo MacBook Controller Pencil"
        windowID = window.windowID
        encoder = CanvasEncoder()
        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        activeStream = stream
        mailbox.select(stream)
        do {
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: captureQueue)
        } catch {
            finish("Couldn’t read the shared window: " + error.localizedDescription); return
        }
        onWindowSelected()
        // onWindowSelected can stop synchronously if the control session disappeared.
        guard activeStream === stream else { return }
        status("Starting the shared window…", clear: true)
        startWatch()
        stream.startCapture { [weak self, weak stream] error in
            guard let error else { return }
            DispatchQueue.main.async {
                guard let self, let stream, self.activeStream === stream else { return }
                self.finish("Couldn’t share the window: " + error.localizedDescription)
            }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.activeStream === stream else { return }
            self.finish("Window sharing ended: " + error.localizedDescription)
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sample.isValid,
              let attachments = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                                    as? [[SCStreamFrameInfo: Any]])?.first,
              let value = attachments[.status] as? Int, let frameStatus = SCFrameStatus(rawValue: value) else { return }
        if frameStatus == .idle { return } // Static documents remain drawable indefinitely.
        guard frameStatus == .complete || frameStatus == .started else {
            mailbox.offer(.unavailable, from: stream)
            return
        }
        guard let image = sample.imageBuffer, let screen = Self.rectangle(attachments[.screenRect]),
              let content = Self.rectangle(attachments[.contentRect]), let scale = attachments[.scaleFactor] as? CGFloat,
              let next = CanvasCaptureGeometry(screen: screen, content: content, scale: scale,
                surface: CGSize(width: CVPixelBufferGetWidth(image), height: CVPixelBufferGetHeight(image))) else { return }
        mailbox.offer(.frame(image, next, sample.presentationTimeStamp), from: stream)
    }

    private func receive(_ stream: SCStream, output: CanvasCaptureMailbox.Output, intermediateChange: Bool) {
        guard activeStream === stream, let encoder else { return }
        guard case let .frame(image, next, time) = output else {
            pause("The shared window is unavailable. Bring it forward on your Mac."); return
        }
        if intermediateChange || geometry != next {
            minimumRevision &+= 1
            interruptStroke()
            geometry = next
            status("Updating the drawing area…", clear: true)
            status("", clear: false)
        }
        let revision = minimumRevision
        onSample { [weak self, weak stream] completion in
            encoder.encode(image, geometry: next, revision: revision, at: time) { frame in
                completion(frame)
                if frame == nil {
                    DispatchQueue.main.async {
                        guard let self, let stream, self.activeStream === stream else { return }
                        self.finish("Couldn’t encode the shared window. Try sharing it again.")
                    }
                }
            }
        }
    }

    private static func rectangle(_ value: Any?) -> CGRect? {
        if let rect = value as? CGRect { return rect }
        guard let dictionary = value as? NSDictionary else { return nil }
        return CGRect(dictionaryRepresentation: dictionary)
    }

    private enum WindowState {
        case visible(CGRect), hidden, closed
    }

    private func windowState(_ id: CGWindowID) -> WindowState {
        // This queries only the chosen window's metadata; it never enumerates images.
        guard let records = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]],
              let record = records.first else { return .closed }
        guard record[kCGWindowIsOnscreen as String] as? Bool == true,
              let bounds = Self.rectangle(record[kCGWindowBounds as String]) else { return .hidden }
        return .visible(bounds)
    }

    private static func matches(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 1 && abs(a.minY - b.minY) < 1 &&
        abs(a.width - b.width) < 1 && abs(a.height - b.height) < 1
    }

    private func frontWindow(at point: CGPoint) -> Int {
        // Quartz is top-left oriented. AppKit's global coordinates are bottom-left
        // oriented relative to the primary screen even when an external display is above it.
        let appKitPoint = NSPoint(x: point.x, y: CGDisplayBounds(CGMainDisplayID()).height - point.y)
        return NSWindow.windowNumber(at: appKitPoint, belowWindowWithWindowNumber: 0)
    }

    /// Validates the current window geometry against the displayed frame and
    /// resolves an input coordinate to a Quartz point. A rejected move ends the stroke.
    func point(x: Double, y: Double, revision: UInt64, begin: Bool) -> CGPoint? {
        guard let id = windowID, revision == minimumRevision, let geometry,
              begin || heldPoint != nil, let result = geometry.point(x: x, y: y) else {
            interruptStroke(); return nil
        }
        guard case let .visible(bounds) = windowState(id), Self.matches(bounds, geometry.screen) else {
            pause("The window moved or resized. Wait for the updated view."); return nil
        }
        guard frontWindow(at: result) == Int(id) else {
            interruptStroke()
            status("Bring the shared Mac window forward, then lift the Pencil and try again.",
                   clear: false, repeatForNewStroke: begin)
            return nil
        }
        heldPoint = result
        status("", clear: false)
        return result
    }

    func endStroke() { heldPoint = nil }

    private func interruptStroke() {
        guard heldPoint != nil else { return }
        heldPoint = nil
        onRelease()
    }

    private func pause(_ message: String) {
        if geometry != nil { minimumRevision &+= 1 }
        geometry = nil
        interruptStroke()
        status(message, clear: true)
    }

    private func startWatch() {
        // A motionless Pencil still needs a mouse-up if the selected window moves,
        // closes or another window covers the tip. Idle ScreenCaptureKit frames may never arrive.
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + .milliseconds(80), repeating: .milliseconds(80), leeway: .milliseconds(12))
        timer.setEventHandler { [weak self] in
            guard let self, let id = self.windowID else { return }
            switch self.windowState(id) {
            case .closed:
                self.finish("The shared window was closed.")
            case .hidden:
                self.pause("Bring the shared window back onto your Mac display.")
            case let .visible(bounds):
                if let geometry = self.geometry, !Self.matches(bounds, geometry.screen) {
                    self.pause("The window moved or resized. Wait for the updated view.")
                } else if let point = self.heldPoint, self.frontWindow(at: point) != Int(id) {
                    self.interruptStroke()
                    self.status("Bring the shared Mac window forward, then lift the Pencil and try again.", clear: false)
                }
            }
        }
        watch = timer
        timer.resume()
    }
}

/// ScreenCaptureKit owns a small pool of surfaces. Hold at most one awaiting
/// main-thread geometry validation, even if an unrelated AppKit event stalls it.
private final class CanvasCaptureMailbox {
    enum Output {
        case unavailable
        case frame(CVPixelBuffer, CanvasCaptureGeometry, CMTime)

        var geometry: CanvasCaptureGeometry? {
            if case let .frame(_, geometry, _) = self { return geometry }
            return nil
        }
    }

    private let lock = NSLock()
    private weak var stream: SCStream?
    private var latest: Output?
    private var changed = false
    private var scheduled = false
    private let deliver: (SCStream, Output, Bool) -> Void

    init(deliver: @escaping (SCStream, Output, Bool) -> Void) { self.deliver = deliver }

    func select(_ stream: SCStream?) {
        lock.lock()
        self.stream = stream
        latest = nil
        changed = false
        lock.unlock()
    }

    func offer(_ output: Output, from stream: SCStream) {
        lock.lock()
        guard stream === self.stream else { lock.unlock(); return }
        if let latest, latest.geometry != output.geometry { changed = true }
        latest = output
        let schedule = !scheduled
        scheduled = true
        lock.unlock()
        if schedule { DispatchQueue.main.async { self.drain() } }
    }

    private func drain() {
        lock.lock()
        let selected = stream, output = latest, intermediateChange = changed
        latest = nil
        changed = false
        scheduled = false
        lock.unlock()
        if let selected, let output { deliver(selected, output, intermediateChange) }
    }
}
