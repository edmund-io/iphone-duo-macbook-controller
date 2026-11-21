import AppKit
import Combine
import CoreGraphics

final class ReceiverModel: ObservableObject {
    @Published private(set) var status = "Starting…"
    @Published private(set) var connected = false
    @Published private(set) var pairingKey = ""
    @Published private(set) var accessibility = false
    @Published var directEnabled = UserDefaults.standard.bool(forKey: "allowDirectWiFi") {
        didSet {
            UserDefaults.standard.set(directEnabled, forKey: "allowDirectWiFi")
            server.setDirectEnabled(directEnabled)
        }
    }

    private let server = ReceiverServer()
    private let input = MacInput()
    private var catalog: [MacShortcut] = []
    private var loadingCatalog = false
    private var runningShortcut = false
    private var session = UUID()
    private var sentPermissionNotice = false
    private var permissionsTimer: Timer?
    private var displayObserver: NSObjectProtocol?

    func start() {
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
        input.releaseAll()
        permissionsTimer?.invalidate()
        if let displayObserver { NotificationCenter.default.removeObserver(displayObserver) }
        server.stop()
    }

    func forget() {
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
            server.send(.notice("Allow Accessibility in Duo Receiver on your Mac to use the trackpad, Pencil, and media keys."))
        }
        return false
    }

    private func connectionChanged(_ isConnected: Bool) {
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
                             supportsBluetoothAssist: server.canAssistActiveSession ? true : nil))
    }

    private func receive(_ message: WireMessage) {
        guard connected else { return }
        switch message {
        case let .input(action):
            switch action {
            case .releaseAll, .dragEnd, .pencilUp: input.handle(action)
            default: if canPost() { input.handle(action) }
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
