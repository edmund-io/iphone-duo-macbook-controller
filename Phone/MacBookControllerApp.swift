import SwiftUI

@main
struct MacBookControllerApp: App {
    var body: some Scene {
        WindowGroup { PadScreen() }
    }
}

private enum PadMode: String {
    case trackpad = "Trackpad"
    case pencil = "Pencil"
}

private enum PadSheet: String, Identifiable {
    case connection, controls, editDeck, guide, nowPlaying
    var id: Self { self }
}

private struct PadLayout<Content: View>: View {
    @Environment(\.toolbarVerticalEdge) private var toolbarEdge
    @State private var wide = false
    @ViewBuilder let content: (_ wide: Bool, _ toolbarEdge: HorizontalEdge?) -> Content

    var body: some View {
        content(wide, toolbarEdge)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                // The input surface shrinks above the keyboard; its toolbar layout follows the window.
                Color.clear
                    .onGeometryChange(for: Bool.self, of: { $0.size.width >= 600 && $0.size.height >= 500 }) {
                        wide = $0
                    }
                    .ignoresSafeArea(.keyboard)
            }
    }
}

private struct PadScreen: View {
    @StateObject private var connection = PadConnection()
    @StateObject private var wheel = ThumbWheelSession()
    @State private var hinge: DeviceHinge.Status?
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.scenePhase) private var scene
    @State private var mode = PadMode.trackpad
    @State private var sheet: PadSheet?
    @State private var keyboardSession: UUID?
    @State private var cancelGeneration = 0
    @State private var fitRequest = 0
    @AppStorage("hapticsEnabled") private var haptics = true
    @AppStorage("deckButtons") private var deckData = Data()
    @AppStorage("fullscreen") private var fullscreen = false

    private var buttons: [DeckButton] {
        (try? JSONDecoder().decode([DeckButton].self, from: deckData)) ?? DeckButton.defaults
    }

    private var connectionDescription: String {
        guard connection.connected else { return connection.pairedPeer.map { "Reconnecting to \($0)" } ?? "Connect to Mac" }
        let mac = connection.pairedPeer ?? "Mac"
        if let route = connection.activeRoute { return "Connected to \(mac) via \(route)" }
        return "Connected to \(mac)"
    }

    private func selectMode(_ next: PadMode) {
        guard mode != next else { return }
        wheel.cancel()
        mode = next
        if next == .pencil {
            if scene == .active, Self.pencilOSAvailable { connection.requestCanvas() }
        } else {
            connection.stopCanvas()
        }
    }

    var body: some View {
        ZStack {
            if fullscreen {
                PadLayout { wide, _ in
                    let folded = isFolded(wide: wide)
                    surface(unfolded: !folded)
                        .overlay { if folded && keyboardSession != nil { thumbWheel } }
                        .ignoresSafeArea(.container, edges: [.top, .horizontal])
                        .safeAreaInset(edge: .bottom, spacing: 0) {
                            dock(folded: folded).padding(.horizontal, 8).padding(.vertical, 3)
                        }
                        .background { trackpadBackground.ignoresSafeArea() }
                        .overlay {
                            if folded && keyboardSession == nil { thumbWheel.ignoresSafeArea(.container) }
                        }
                        .toolbarVisibility(.hidden, for: .navigationBar, .statusBar)
                }
            } else {
                standardLayout
            }
        }
        .background(alignment: .bottomLeading) {
            RemoteKeyboard(sessionID: activeKeyboardSession, send: { id, action in
                guard activeKeyboardSession == id else { return }
                connection.send(.input(action))
            }, dismiss: { id in
                if keyboardSession == id { keyboardSession = nil }
            })
            .frame(width: 1, height: 1)
        }
        .persistentSystemOverlays(fullscreen && sheet == nil && keyboardSession == nil ? .hidden : .automatic)
        .onGeometryChange(for: CGSize.self, of: { $0.size }) { _, _ in wheel.cancel() }
        .onChange(of: scene, initial: true) { _, new in
            if new != .active {
                keyboardSession = nil
                wheel.cancel()
            }
            switch new {
            case .active:
                connection.start()
            case .inactive:
                connection.stopCanvas()
                connection.send(.input(.releaseAll))
            default:
                connection.stopCanvas()
                connection.send(.input(.releaseAll))
                connection.stop()
                if sheet == .connection && connection.pairedPeer != nil { sheet = nil }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in
            if scene == .active { connection.start() }
        }
        .onHingeChange { old, new in
            hinge = new.hinge?.status
            if old.hinge?.status != new.hinge?.status {
                cancelGeneration += 1
                wheel.cancel()
            }
        }
        .onChange(of: sheet) { _, new in
            if new != nil { keyboardSession = nil }
            wheel.cancel()
        }
        .onChange(of: fullscreen) { _, _ in wheel.cancel() }
        .onChange(of: connection.inputSessionID) { _, new in
            if keyboardSession != new { keyboardSession = nil }
            wheel.cancel()
        }
        .onChange(of: connection.notice) { _, notice in
            if notice != nil {
                keyboardSession = nil
                wheel.cancel()
            }
        }
        .onChange(of: connection.nowPlaying == nil) { _, empty in
            if empty && sheet == .nowPlaying { sheet = nil }
        }
        .sheet(item: $sheet) { item in
            NavigationStack {
                sheetContent(item)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { sheet = nil }
                        }
                    }
            }
            .connectionNotice(connection, visible: true)
        }
        .connectionNotice(connection, visible: sheet == nil)
    }

    private var standardLayout: some View {
        NavigationStack {
            PadLayout { wide, edge in
                let folded = isFolded(wide: wide)
                let usesSidebar = (folded || !wide) && edge != nil
                VStack(spacing: 10) {
                    if !usesSidebar {
                        HStack(spacing: 12) {
                            Picker("Input mode", selection: Binding(get: { mode }, set: selectMode)) {
                                Text("Trackpad").tag(PadMode.trackpad)
                                Text("Pencil").tag(PadMode.pencil)
                            }
                            .pickerStyle(.segmented)
                            .frame(maxWidth: wide ? 360 : .infinity)
                            Spacer(minLength: 0)
                            if folded || !wide {
                                keyboardButton
                                controlsButton
                            }
                        }
                    }
                    VStack(spacing: 0) {
                        surface(unfolded: !folded)
                            .overlay { if folded { thumbWheel } }
                        if wide && !folded {
                            dock(folded: folded).padding(.horizontal, 8).padding(.vertical, 3)
                        }
                    }
                    .background { trackpadBackground }
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 6)
                .navigationTitle(usesSidebar ? "" : (wide ? "iPhone Duo MacBook Controller" : "MacBook Controller"))
                .navigationSubtitle(usesSidebar ? "" : connection.activeRoute ?? "")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Mac connection", systemImage: connectionSymbol) { sheet = .connection }
                            .accessibilityLabel("\(connectionDescription). Connection settings")
                            .accessibilityIdentifier("Mac connection")
                    }
                    if usesSidebar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button(mode == .trackpad ? "Switch to Pencil" : "Switch to Trackpad",
                                   systemImage: mode == .trackpad ? "hand.point.up.left" : "applepencil") {
                                selectMode(mode == .trackpad ? .pencil : .trackpad)
                            }
                            .accessibilityLabel("Input mode, \(mode.rawValue)")
                            .accessibilityHint(mode == .trackpad ? "Switch to Pencil" : "Switch to Trackpad")
                            .accessibilityIdentifier("Input mode")
                        }
                        .visibilityPriority(.high)
                        ToolbarItem(placement: .topBarTrailing) { keyboardButton }
                            .visibilityPriority(.high)
                        ToolbarItem(placement: .topBarTrailing) { controlsButton }
                            .visibilityPriority(.high)
                        ToolbarOverflowMenu { options }
                    } else {
                        ToolbarItem(placement: .topBarTrailing) {
                            Menu { options } label: { Image(systemName: "ellipsis.circle") }
                                .accessibilityLabel("Options")
                        }
                    }
                }
            }
        }
    }

    private var connectionSymbol: String {
        guard connection.connected else { return "laptopcomputer" }
        switch connection.activeRoute {
        case "Wi‑Fi", "Direct Wi‑Fi": return "wifi"
        case "Direct Wi‑Fi + Bluetooth": return "antenna.radiowaves.left.and.right"
        case "USB‑C": return "cable.connector"
        default: return "link"
        }
    }

    private func isFolded(wide: Bool) -> Bool {
        hinge.map { $0 == .closed } ?? !wide
    }

    private var activeKeyboardSession: UUID? {
        guard scene == .active, sheet == nil, connection.notice == nil, connection.connected,
              connection.supportsKeyboard, keyboardSession == connection.inputSessionID else { return nil }
        return keyboardSession
    }

    private var keyboardButton: some View {
        Button {
            if keyboardSession != nil {
                keyboardSession = nil
            } else if connection.supportsKeyboard {
                keyboardSession = connection.inputSessionID
            } else {
                connection.notice = "Update iPhone Duo MacBook Controller Receiver on your Mac to use the keyboard."
            }
        } label: {
            Image(systemName: keyboardSession == nil ? "keyboard" : "keyboard.chevron.compact.down")
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .disabled(!connection.connected)
        .accessibilityLabel(keyboardSession == nil ? "Show keyboard" : "Hide keyboard")
        .accessibilityIdentifier("Keyboard")
    }

    private var controlsButton: some View {
        Button { sheet = .controls } label: {
            Label {
                Text("Controls")
            } icon: {
                Image(systemName: "square.grid.2x2")
                    .overlay(alignment: .bottomTrailing) {
                        if connection.nowPlaying?.playing == true {
                            Circle().fill(.tint)
                                .frame(width: 7, height: 7)
                                .padding(1)
                                .background(.background, in: Circle())
                                .offset(x: 3, y: 3)
                        }
                    }
            }
        }
        .accessibilityLabel("Controls")
        .accessibilityValue(connection.nowPlaying?.playing == true ? "Media playing" : "")
    }

    @ViewBuilder private var options: some View {
        canvasActions
        Button("Enter Fullscreen", systemImage: "arrow.up.left.and.arrow.down.right") { fullscreen = true }
        Button("Gesture guide", systemImage: "hand.draw") { sheet = .guide }
        Toggle("Haptic feedback", systemImage: "waveform", isOn: $haptics)
    }

    @ViewBuilder private var canvasActions: some View {
        if mode == .pencil, connection.canvasRequested {
            Button("Fit window", systemImage: "arrow.up.left.and.down.right.magnifyingglass") { fitRequest += 1 }
            Button("Stop sharing", systemImage: "stop.circle") { connection.stopCanvas() }
        }
    }

    private func dock(folded: Bool) -> some View {
        HStack(spacing: 6) {
            if buttons.isEmpty && (folded || connection.nowPlaying == nil) {
                Spacer(minLength: 0)
            } else {
                DeckControls(buttons: buttons, connection: connection, haptics: haptics, inRow: true,
                             openNowPlaying: folded ? nil : { sheet = .nowPlaying })
            }
            if fullscreen && folded, let item = connection.nowPlaying {
                Button { sheet = .nowPlaying } label: {
                    Image(systemName: item.playing ? "waveform" : "pause.circle")
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Now playing, " + item.title)
                .accessibilityIdentifier("Now Playing indicator")
            }
            keyboardButton
            if fullscreen {
                Menu {
                    canvasActions
                    Button(mode == .trackpad ? "Switch to Pencil" : "Switch to Trackpad",
                           systemImage: mode == .trackpad ? "applepencil" : "hand.point.up.left") {
                        selectMode(mode == .trackpad ? .pencil : .trackpad)
                    }
                    Button("Edit controls", systemImage: "slider.horizontal.3") { sheet = .editDeck }
                    Button(connection.activeRoute.map { "Connected via \($0)" } ?? "Mac connection",
                           systemImage: "link") { sheet = .connection }
                    Button("Exit Fullscreen", systemImage: "arrow.down.right.and.arrow.up.left") { fullscreen = false }
                } label: {
                    Image(systemName: "ellipsis").font(.body.weight(.semibold))
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("Fullscreen options")
            } else {
                Button { sheet = .editDeck } label: {
                    Image(systemName: "slider.horizontal.3").font(.body.weight(.medium))
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("Edit controls")
            }
        }
        .tint(.primary)
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private var trackpadBackground: some View {
        if mode == .trackpad { TrackpadBackground().allowsHitTesting(false).accessibilityHidden(true) }
    }

    @ViewBuilder private func surface(unfolded: Bool) -> some View {
        ZStack {
            if mode == .pencil {
                RoundedRectangle(cornerRadius: fullscreen ? 0 : 16).fill(Color(uiColor: .secondarySystemBackground))
            }
            if !connection.connected {
                VStack(spacing: 8) {
                    if connection.checkingSavedPairing {
                        ProgressView("Checking saved pairing…")
                    } else if let mac = connection.pairedPeer {
                        ProgressView().accessibilityHidden(true)
                        Text("Reconnecting to \(mac)…").font(.headline)
                        Text("Keep the receiver open on your Mac.").foregroundStyle(.secondary)
                        if mode == .pencil, Self.pencilOSAvailable, !connection.waitingToRequestCanvas {
                            shareWindowButton
                        }
                    } else {
                        Image(systemName: "laptopcomputer").font(.largeTitle)
                        Text("Connect to your Mac").font(.headline)
                        Text("Open iPhone Duo MacBook Controller Receiver on your Mac to pair.")
                            .foregroundStyle(.secondary)
                        Button("Choose Mac") { sheet = .connection }.buttonStyle(.bordered)
                    }
                }
                .multilineTextAlignment(.center)
                .padding()
            } else if mode == .pencil && !Self.pencilOSAvailable {
                ContentUnavailableView("Pencil needs iOS 27.2", systemImage: "applepencil", description: Text("Update the Duo to use a USB-C Apple Pencil."))
            } else if let sessionID = connection.inputSessionID {
                if mode == .trackpad {
                    trackpad(sessionID: sessionID, unfolded: unfolded)
                } else if connection.supportsWindowCanvas {
                    windowCanvas(sessionID: sessionID)
                } else {
                    ContentUnavailableView("Update the receiver on your Mac to use Pencil", systemImage: "macwindow")
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var shareWindowButton: some View {
        Button("Share Mac window", systemImage: "macwindow") { connection.requestCanvas() }
            .buttonStyle(.borderedProminent)
    }

    @ViewBuilder private func windowCanvas(sessionID: UUID) -> some View {
        if scene != .active {
            Color(uiColor: .secondarySystemBackground)
        } else if connection.canvasRequested {
            CanvasSurface(frames: connection.canvasFrames, enabled: sheet == nil,
                          fitRequest: fitRequest, interruption: connection.canvasInterruption) { action in
                guard connection.inputSessionID == sessionID, connection.canvasRequested else { return }
                connection.send(.input(action))
            } decodeFailed: {
                guard connection.inputSessionID == sessionID, connection.canvasRequested else { return }
                connection.stopCanvas()
                connection.notice = "Couldn’t display the Mac window. Try sharing it again."
            }
            .id(sessionID)
            .id(cancelGeneration)
            .clipShape(RoundedRectangle(cornerRadius: fullscreen ? 0 : 16))
            if let status = connection.canvasStatus {
                VStack {
                    Text(status)
                        .font(.callout)
                        .padding(8)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                    Spacer()
                }
                .padding(8)
                .allowsHitTesting(false)
            }
        } else {
            VStack(spacing: 10) {
                Text(connection.canvasStatus ?? "Choose a Mac window to draw on.")
                    .multilineTextAlignment(.center)
                shareWindowButton
            }
            .padding()
        }
    }

    private func trackpad(sessionID: UUID, unfolded: Bool) -> some View {
        TouchSurface(enabled: scene == .active && sheet == nil,
                     haptics: haptics, supportsNavigationGestures: connection.supportsNavigationGestures,
                     unfolded: unfolded, onContactsChanged: wheel.padContactsChanged) {
            send($0, sessionID: sessionID)
        }
        .id(sessionID)
        .id(cancelGeneration)
        .clipShape(RoundedRectangle(cornerRadius: fullscreen ? 0 : 16))
    }

    @ViewBuilder private var thumbWheel: some View {
        if mode == .trackpad, scene == .active, sheet == nil, connection.notice == nil,
           let sessionID = connection.inputSessionID {
            ThumbWheel(session: wheel) { send($0, sessionID: sessionID) }
                .frame(width: ThumbWheel.size.width)
                .frame(minHeight: 44, idealHeight: ThumbWheel.size.height, maxHeight: ThumbWheel.size.height)
                .padding(.horizontal, 4)
                .frame(maxWidth: .infinity, maxHeight: .infinity,
                       alignment: layoutDirection == .rightToLeft ? .leading : .trailing)
                .id(sessionID)
                .id(cancelGeneration)
        }
    }

    private func send(_ action: InputAction, sessionID: UUID) {
        guard connection.inputSessionID == sessionID else { return }
        connection.send(.input(action))
    }

    private static var pencilOSAvailable: Bool {
        if #available(iOS 27.2, *) { return true }
        return false
    }

    @ViewBuilder private func sheetContent(_ item: PadSheet) -> some View {
        switch item {
        case .connection:
            ConnectionSettings(connection: connection)
        case .guide:
            List {
                Section("Trackpad") {
                    LabeledContent("Move pointer", value: "Slide one finger")
                    LabeledContent("Click / double-click", value: "Tap once / twice")
                    LabeledContent("Right-click", value: "Tap two fingers down together, then lift")
                    LabeledContent("Scroll", value: "Slide two fingers")
                    LabeledContent("Folded scroll wheel", value: "In fullscreen, find the wheel halfway down the screen’s right edge. Slide up to scroll down, flick to coast, and touch the wheel to stop.")
                    LabeledContent("Unfolded pointer", value: "Move slowly to aim. Sweep quickly to travel farther.")
                    LabeledContent("Drag and drop", value: "Hold for the haptic, move, then lift the last finger")
                    LabeledContent("Continue a drag", value: "Add another finger to steer. Keep one finger down as you replace the other.")
                    LabeledContent("Zoom in / out", value: "Spread / pinch two fingers in Safari, Chrome, or Preview")
                    LabeledContent("Next / previous Space", value: "Swipe three fingers left / right")
                    LabeledContent("Mission Control / App Exposé", value: "Swipe three fingers up / down")
                    LabeledContent("Browser Back / Forward", value: "Swipe four fingers right / left in Safari or Chrome")
                }
                Section("Keyboard") {
                    Text("Click a text field on the Mac, then tap the keyboard button on the Duo. Type with the iPhone keyboard and use the trackpad above it to click another field.")
                    LabeledContent("Mac keys", value: "Use Tab to move to the next field, the arrows to move the cursor, or Esc to dismiss a dialog. Return and Backspace work in the active Mac app.")
                    LabeledContent("Hide the keyboard", value: "Tap Done above the keys or tap the keyboard button again.")
                }
                Section("Now Playing") {
                    Text("Tap the artwork in the control row for playback details. When folded, open Controls or use the playback indicator in fullscreen.")
                }
                Section("Pencil") {
                    Text("Switch to Pencil, then choose your document window in the picker on your Mac. Select a brush in the Mac app and draw directly on the document on your Duo.")
                    LabeledContent("Zoom or pan the window", value: "Pinch or slide two fingers between strokes. Choose Fit window in the options menu to reset.")
                    LabeledContent("Start sharing again", value: "Tap Share Mac window after you cancel the picker, stop sharing, lock the Duo, or disconnect.")
                }
            }
            .navigationTitle("Gesture guide")
            .navigationBarTitleDisplayMode(.inline)
        case .controls:
            VStack(alignment: .leading, spacing: 12) {
                if let item = connection.nowPlaying {
                    NavigationLink {
                        NowPlayingDetails(connection: connection)
                    } label: {
                        NowPlayingCard(item: item, artwork: connection.nowPlayingArtwork)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("Now Playing card")
                }
                DeckControls(buttons: buttons, connection: connection, haptics: haptics, inRow: false)
            }
                .padding()
                .navigationTitle("Controls")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        NavigationLink("Edit") { editor }
                    }
                }
        case .nowPlaying:
            NowPlayingDetails(connection: connection)
        case .editDeck:
            editor
        }
    }

    private var editor: some View {
        DeckEditor(buttons: Binding(get: { buttons }, set: { updated in
            if let data = try? JSONEncoder().encode(updated) { deckData = data }
        }), connection: connection)
    }
}

private extension View {
    func connectionNotice(_ connection: PadConnection, visible: Bool) -> some View {
        alert("Mac receiver", isPresented: Binding(get: { visible && connection.notice != nil }, set: { shown in
            if !shown && visible { connection.notice = nil }
        })) {
            Button("OK") { connection.notice = nil }
        } message: { Text(connection.notice ?? "") }
    }
}

private struct ConnectionSettings: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var connection: PadConnection
    @State private var peer = ""
    @State private var key = ""

    var body: some View {
        Form {
            Section("Connection") {
                Text(connection.status)
                if let route = connection.activeRoute {
                    LabeledContent("Active connection", value: route)
                }
                if let paired = connection.pairedPeer {
                    LabeledContent("Saved Mac", value: paired)
                    Button("Forget this Mac", role: .destructive) { connection.forget() }
                }
            }
            Section {
                Toggle("Direct Wi-Fi + Bluetooth", isOn: Binding(
                    get: { connection.directWiFiEnabled },
                    set: { connection.setDirectWiFiEnabled($0) }
                ))
                .accessibilityIdentifier("Direct wireless mode")
                if let detail = connection.bluetoothStatus {
                    Text(detail).font(.footnote).foregroundStyle(.secondary)
                }
            } footer: {
                Text("Turn on Allow direct Wi-Fi in the Mac receiver to connect without a router. Bluetooth helps deliver pointer movement. USB-C takes priority when plugged in.")
            }
            if connection.pairedPeer == nil && !connection.checkingSavedPairing {
                Section("Nearby Macs") {
                    if connection.peers.isEmpty {
                        Text("Open iPhone Duo MacBook Controller Receiver on your Mac and allow Local Network access on both devices. Connect by USB-C, shared Wi-Fi, or direct Wi-Fi.")
                            .foregroundStyle(.secondary)
                    } else {
                        Picker("Mac", selection: $peer) {
                            Text("Choose a Mac").tag("")
                            ForEach(connection.peers, id: \.self) { Text($0).tag($0) }
                        }
                    }
                }
                Section {
                    SecureField("Pairing key", text: $key)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .privacySensitive()
                        .submitLabel(.done)
                    Button("Pair with Mac") { connection.pair(peer: peer, key: key.trimmingCharacters(in: .whitespacesAndNewlines)) }
                        .disabled(!connection.peers.contains(peer) || key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } header: {
                    Text("Pairing key")
                } footer: {
                    Text("Copy the key from the receiver’s menu on your Mac. Use Universal Clipboard to paste it here, or enter it by hand.")
                }
            }
        }
        .onChange(of: connection.peers, initial: true) { _, peers in
            if !peers.contains(peer) { peer = peers.count == 1 ? peers[0] : "" }
        }
        .onChange(of: connection.connected) { _, connected in
            if connected { key = "" }
        }
        .onChange(of: connection.pairedPeer) { previous, saved in
            if previous == nil && saved != nil && connection.connected { dismiss() }
        }
        .navigationTitle("Mac connection")
        .navigationBarTitleDisplayMode(.inline)
    }
}
