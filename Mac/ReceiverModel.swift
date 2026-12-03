import AppKit
import Combine
import CoreGraphics

final class ReceiverModel: ObservableObject {
    @Published private(set) var status = "Starting…"
    @Published private(set) var connected = false
    @Published private(set) var pairingKey = ""
    @Published private(set) var accessibility = false
    @Published private(set) var canvasStatus: String?
    @Published private(set) var nowPlayingHint: String?
    @Published var shareNowPlaying = UserDefaults.standard.bool(forKey: "shareNowPlaying") {
        didSet {
            UserDefaults.standard.set(shareNowPlaying, forKey: "shareNowPlaying")
            refreshNowPlaying()
        }
    }
    @Published var directEnabled = UserDefaults.standard.bool(forKey: "allowDirectWiFi") {
        didSet {
            UserDefaults.standard.set(directEnabled, forKey: "allowDirectWiFi")
            server.setDirectEnabled(directEnabled)
        }
    }

    private let server = ReceiverServer()
    private let input = MacInput()
    private let canvas = WindowCanvas()
    private var canvasID: UUID?
    private var video: CanvasVideoSender?
    private var videoGeneration: UUID?
    private var catalog: [MacShortcut] = []
    private var loadingCatalog = false
    private var runningShortcut = false
    private var session = UUID()
    private var sentPermissionNotice = false
    private var permissionsTimer: Timer?
    private var displayObserver: NSObjectProtocol?
    private var playbackObserver: NowPlayingObserver?
    private var playbackSubscription = false
    private var playbackGeneration = UUID()

    func start() {
        input.windowPencilPoint = { [weak canvas] x, y, revision, begin in
            canvas?.point(x: x, y: y, revision: revision, begin: begin)
        }
        input.windowStrokeEnded = { [weak canvas] in canvas?.endStroke() }
        canvas.onRelease = { [weak input] in input?.releaseWindowPencil() }
        canvas.onWindowSelected = { [weak self] in self?.startCanvasVideo() }
        canvas.onSample = { [weak self] encode in self?.video?.submitLatest(encode) }
        canvas.onStatus = { [weak self] message, clearFrame in
            guard let self, let id = self.canvasID else { return }
            self.canvasStatus = message.isEmpty ? "Sharing your drawing window with the Duo." : message
            self.server.send(.canvasStatus(id: id, message: message, ended: false,
                                           clearFrame: clearFrame, minimumRevision: clearFrame ? self.canvas.minimumRevision : nil))
        }
        canvas.onStop = { [weak self] reason in self?.stopCanvas(reason) }
        server.onMessage = { [weak self] message in self?.receive(message) }
        server.onConnectionChange = { [weak self] connected in self?.connectionChanged(connected) }
        server.onStatus = { [weak self] status in self?.status = status }
        server.setDirectEnabled(directEnabled)
        input.updateDisplays()
        refreshPermission()
        permissionsTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            self?.refreshPermission()
        }
        displayObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.input.updateDisplays()
            if self.connected { self.sendWelcome() }
        }
        server.start()
        pairingKey = server.pairingKey
    }

    func stop() {
        resetNowPlaying()
        stopCanvas()
        input.releaseAll()
        permissionsTimer?.invalidate()
        if let displayObserver { NotificationCenter.default.removeObserver(displayObserver) }
        server.stop()
    }

    func forget() {
        stopCanvas()
        input.releaseAll()
        server.forget()
        pairingKey = server.pairingKey
    }

    func refreshPermission() {
        let granted = CGPreflightPostEventAccess()
        if accessibility != granted {
            input.releaseAll()
            accessibility = granted
            sentPermissionNotice = false
        }
    }

    func requestPermission() {
        _ = CGRequestPostEventAccess()
        refreshPermission()
        if !accessibility, let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    private func canPost() -> Bool {
        if accessibility { return true }
        if !sentPermissionNotice {
            sentPermissionNotice = true
            server.send(.notice("On your Mac, allow Accessibility for iPhone Duo MacBook Controller Receiver to use the trackpad, keyboard, Pencil, and media keys."))
        }
        return false
    }

    private func connectionChanged(_ isConnected: Bool) {
        resetNowPlaying()
        stopCanvas(notify: false)
        input.releaseAll()
        session = UUID()
        sentPermissionNotice = false
        catalog = []
        loadingCatalog = false
        connected = isConnected
        if isConnected {
            refreshPermission()
            sendWelcome()
            _ = canPost()
        }
    }

    private func sendWelcome() {
        server.send(.welcome(aspectRatio: input.displayAspectRatio, supportsNavigationGestures: true,
                             supportsBluetoothAssist: server.usesDirectWiFi ? true : nil, supportsWindowCanvas: true,
                             supportsNowPlaying: true, supportsKeyboard: true))
    }

    private func resetNowPlaying() {
        playbackGeneration = UUID()
        playbackSubscription = false
        playbackObserver?.stop()
        playbackObserver = nil
        nowPlayingHint = nil
    }

    func refreshNowPlaying() {
        let generation = UUID()
        playbackGeneration = generation
        playbackObserver?.stop()
        playbackObserver = nil
        nowPlayingHint = nil
        guard shareNowPlaying else {
            if connected && playbackSubscription { server.send(.nowPlaying(nil)) }
            return
        }
        guard NowPlayingObserver.executable != nil else {
            nowPlayingHint = NowPlayingObserver.setupHint
            if connected && playbackSubscription { server.send(.nowPlaying(nil)) }
            return
        }
        guard connected, playbackSubscription else { return }
        let observer = NowPlayingObserver(send: { [weak self] message in
            DispatchQueue.main.async {
                guard let self, self.playbackGeneration == generation else { return }
                self.server.send(message)
            }
        }, failed: { [weak self] hint in
            DispatchQueue.main.async {
                guard let self, self.playbackGeneration == generation else { return }
                self.nowPlayingHint = hint
                self.server.send(.nowPlaying(nil))
            }
        })
        playbackObserver = observer
        observer.start()
    }

    private func receive(_ message: WireMessage) {
        guard connected else { return }
        switch message {
        case .subscribeNowPlaying:
            guard !playbackSubscription else { return }
            playbackSubscription = true
            refreshNowPlaying()
        case let .input(action):
            switch action {
            case .releaseAll, .dragEnd, .pencilUp: input.handle(action)
            case .pencilDown, .pencilMove:
                // A window session must never fall back to screen-wide coordinates.
                if canvasID == nil, canPost() { input.handle(action) }
            default: if canPost() { input.handle(action) }
            }
        case let .requestCanvas(id):
            guard canvasID != id else { return }
            stopCanvas()
            canvasID = id
            chooseCanvasWindow()
        case let .stopCanvas(id):
            if canvasID == id { stopCanvas(notify: false) }
        case let .canvasVideoLost(id, generation):
            if canvasID == id, videoGeneration == generation {
                stopCanvas("The window preview disconnected. Share the window again.")
            }
        case let .media(key):
            if canPost() { input.media(key) }
        case .listShortcuts:
            loadCatalog()
        case let .runShortcut(id):
            runShortcut(id: id)
        default:
            break
        }
    }

    func chooseCanvasWindow() {
        guard canvasID != nil else { return }
        input.releaseAll()
        videoGeneration = nil
        video?.stop()
        video = nil
        canvasStatus = "Choose a drawing window on this Mac."
        canvas.chooseWindow()
    }

    private func startCanvasVideo() {
        guard let id = canvasID else { return }
        video?.stop()
        let sender = CanvasVideoSender()
        let generation = UUID()
        videoGeneration = generation
        video = sender
        sender.start(interface: server.activeInterface, direct: server.usesDirectWiFi, onOffer: { [weak self, weak sender] port, key in
            guard let self, let sender, self.video === sender else { return }
            self.server.send(.canvasOffer(id: id, port: port, key: key, generation: generation))
        }, onReady: { [weak self, weak sender] in
            guard let self, let sender, self.video === sender else { return }
            self.canvasStatus = "Sharing your drawing window with the Duo."
        }, onFailure: { [weak self, weak sender] reason in
            guard let self, let sender, self.video === sender else { return }
            self.stopCanvas(reason)
        })
    }

    func stopCanvas(_ reason: String = "Window sharing ended.", notify: Bool = true) {
        guard let id = canvasID else { return }
        canvasID = nil
        videoGeneration = nil
        input.releaseWindowPencil()
        video?.stop()
        video = nil
        canvas.stop()
        canvasStatus = nil
        if notify { server.send(.canvasStatus(id: id, message: reason, ended: true)) }
    }

    private func loadCatalog() {
        guard !loadingCatalog else { return }
        loadingCatalog = true
        let requestSession = session
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result = Result { try ShortcutCatalog.list() }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.connected, self.session == requestSession else { return }
                self.loadingCatalog = false
                switch result {
                case let .success(shortcuts):
                    self.catalog = shortcuts
                    self.server.send(.shortcuts(shortcuts))
                case .failure:
                    self.catalog = []
                    self.server.send(.shortcuts([]))
                    self.server.send(.notice(ShortcutCatalog.CLIError.list.localizedDescription))
                }
            }
        }
    }

    private func runShortcut(id: String) {
        guard let shortcut = ShortcutCatalog.select(id: id, from: catalog) else {
            server.send(.notice(loadingCatalog ? "The Mac is still loading its shortcuts. Try again in a moment." : "That shortcut is unavailable. Refresh the shortcut list on the Duo."))
            return
        }
        guard !runningShortcut else {
            server.send(.notice("A shortcut is already running on the Mac."))
            return
        }
        runningShortcut = true
        let requestSession = session
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try ShortcutCatalog.run(shortcut) }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.runningShortcut = false
                if self.connected, self.session == requestSession, case .failure = result {
                    self.server.send(.notice(ShortcutCatalog.CLIError.run.localizedDescription))
                }
            }
        }
    }
}
