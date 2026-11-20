import SwiftUI

@main
struct DuoPadApp: App {
    var body: some Scene {
        WindowGroup { PadScreen() }
    }
}

private enum PadSheet: String, Identifiable {
    case connection, controls, editDeck, guide
    var id: Self { self }
}

private struct PadScreen: View {
    @StateObject private var connection = PadConnection()
    @Environment(\.scenePhase) private var scene
    @State private var mode = PadMode.trackpad
    @State private var sheet: PadSheet?
    @State private var cancelGeneration = 0
    @AppStorage("hapticsEnabled") private var haptics = true
    @AppStorage("deckButtons") private var deckData = Data()

    private var buttons: [DeckButton] {
        (try? JSONDecoder().decode([DeckButton].self, from: deckData)) ?? DeckButton.defaults
    }

    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                // A short landscape window still needs its full height and width for the pad.
                let wide = proxy.size.width >= 600 && proxy.size.height >= 500
                VStack(spacing: 12) {
                    HStack(spacing: 12) {
                        Picker("Input mode", selection: $mode) {
                            Text("Trackpad").tag(PadMode.trackpad)
                            Text("Pencil").tag(PadMode.pencil)
                        }
                        .pickerStyle(.segmented)
                        .frame(maxWidth: wide ? 360 : .infinity)
                        Spacer(minLength: 0)
                        if !wide {
                            Button("Controls", systemImage: "square.grid.2x2") { sheet = .controls }
                        }
                    }
                    HStack(alignment: .top, spacing: 16) {
                        surface
                        if wide {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text("Controls").font(.headline)
                                    Spacer()
                                    Button("Edit") { sheet = .editDeck }
                                }
                                DeckGrid(buttons: buttons, connection: connection, haptics: haptics)
                            }
                            .frame(width: min(250, proxy.size.width * 0.32))
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 10)
            }
            .navigationTitle("Duo Pad")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        sheet = .connection
                    } label: {
                        Label(connection.connected ? "Connected" : "Connect", systemImage: connection.connected ? "link" : "laptopcomputer")
                    }
                    .accessibilityLabel(connection.connected ? "Connected to \(connection.pairedPeer ?? "Mac"). Connection settings" : "Connect to Mac")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Gesture guide", systemImage: "hand.draw") { sheet = .guide }
                        Toggle("Haptic feedback", systemImage: "waveform", isOn: $haptics)
                    } label: { Image(systemName: "ellipsis.circle") }
                    .accessibilityLabel("Options")
                }
            }
        }
        .onChange(of: scene, initial: true) { _, new in
            if new == .active {
                connection.start()
            } else {
                connection.send(.input(.releaseAll))
                connection.stop()
            }
        }
        .onHingeChange { old, new in
            if old.hinge?.status != new.hinge?.status { cancelGeneration += 1 }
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

    @ViewBuilder private var surface: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 16).fill(Color(uiColor: .secondarySystemBackground))
            if !connection.connected {
                VStack(spacing: 8) {
                    Image(systemName: "laptopcomputer").font(.largeTitle)
                    Text(connection.pairedPeer == nil ? "Connect to your Mac" : "Waiting for your Mac")
                        .font(.headline)
                    Text(connection.pairedPeer == nil ? "Open Duo Receiver on the same Wi-Fi network." : connection.status)
                        .foregroundStyle(.secondary)
                    Button(connection.pairedPeer == nil ? "Choose Mac" : "Connection settings") { sheet = .connection }
                        .buttonStyle(.bordered)
                }
                .multilineTextAlignment(.center)
                .padding()
            } else if mode == .pencil && !Self.pencilOSAvailable {
                ContentUnavailableView("Pencil needs iOS 27.2", systemImage: "applepencil", description: Text("Update the Duo to use a USB-C Apple Pencil."))
            } else {
                TouchSurface(mode: mode, enabled: scene == .active && sheet == nil, aspectRatio: connection.aspectRatio, haptics: haptics) {
                    connection.send(.input($0))
                }
                .id(cancelGeneration)
                .clipShape(RoundedRectangle(cornerRadius: 16))
                if mode == .pencil {
                    VStack {
                        Spacer()
                        Text("Draw inside the frame with Apple Pencil")
                            .font(.caption)
                            .padding(6)
                            .background(.thinMaterial, in: Capsule())
                    }
                    .padding(.bottom, 6)
                    .allowsHitTesting(false)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
                    LabeledContent("Right-click", value: "Tap with two fingers")
                    LabeledContent("Scroll", value: "Slide two fingers")
                    LabeledContent("Drag", value: "Hold, move, then lift")
                }
                Section("Pencil") {
                    Text("Open the Duo flat and connect a USB-C Apple Pencil. Focus a drawing app on your Mac and select its brush. Each point in the frame maps to the same point on the Mac display.")
                }
            }
            .navigationTitle("Gesture guide")
            .navigationBarTitleDisplayMode(.inline)
        case .controls:
            DeckGrid(buttons: buttons, connection: connection, haptics: haptics)
                .padding()
                .navigationTitle("Controls")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        NavigationLink("Edit") { editor }
                    }
                }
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
        alert("Duo Receiver", isPresented: Binding(get: { visible && connection.notice != nil }, set: { shown in
            if !shown && visible { connection.notice = nil }
        })) {
            Button("OK") { connection.notice = nil }
        } message: { Text(connection.notice ?? "") }
    }
}

private struct ConnectionSettings: View {
    @ObservedObject var connection: PadConnection
    @State private var peer = ""
    @State private var key = ""

    var body: some View {
        Form {
            Section("Connection") {
                Text(connection.status)
                if let paired = connection.pairedPeer {
                    LabeledContent("Saved Mac", value: paired)
                    Button("Forget this Mac", role: .destructive) { connection.forget() }
                }
            }
            if connection.pairedPeer == nil {
                Section("Nearby Macs") {
                    if connection.peers.isEmpty {
                        Text("Open Duo Receiver on your Mac, connect both devices to the same Wi-Fi, and allow Local Network access.")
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
                    Text("Copy the key from the Duo Receiver menu on your Mac. Use Universal Clipboard to paste it here, or enter it by hand.")
                }
            }
        }
        .onChange(of: connection.peers, initial: true) { _, peers in
            if !peers.contains(peer) { peer = peers.count == 1 ? peers[0] : "" }
        }
        .onChange(of: connection.connected) { _, connected in
            if connected { key = "" }
        }
        .navigationTitle("Mac connection")
        .navigationBarTitleDisplayMode(.inline)
    }
}
