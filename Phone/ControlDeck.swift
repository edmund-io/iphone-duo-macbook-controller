import SwiftUI

enum DeckButton: Codable, Hashable, Identifiable {
    case media(MediaKey)
    case shortcut(MacShortcut)

    static let defaults: [DeckButton] = [.media(.previous), .media(.playPause), .media(.next), .media(.volumeDown), .media(.volumeUp), .media(.mute)]

    var id: String {
        switch self {
        case .media(let key): return "media:" + key.rawValue
        case .shortcut(let shortcut): return "shortcut:" + shortcut.id
        }
    }

    var title: String {
        switch self {
        case .media(let key): return key.title
        case .shortcut(let shortcut): return shortcut.name
        }
    }

    var symbol: String {
        switch self {
        case .media(let key): return key.symbol
        case .shortcut: return "square.2.layers.3d"
        }
    }
}

private extension MediaKey {
    enum Group {
        case playback, volume
    }

    var group: Group {
        switch self {
        case .previous, .playPause, .next: return .playback
        case .volumeDown, .volumeUp, .mute: return .volume
        }
    }

    var title: String {
        switch self {
        case .playPause: return "Play / pause"
        case .previous: return "Previous"
        case .next: return "Next"
        case .volumeDown: return "Volume down"
        case .volumeUp: return "Volume up"
        case .mute: return "Mute"
        }
    }

    var symbol: String {
        switch self {
        case .playPause: return "playpause.fill"
        case .previous: return "backward.end.fill"
        case .next: return "forward.end.fill"
        case .volumeDown: return "speaker.wave.1.fill"
        case .volumeUp: return "speaker.wave.3.fill"
        case .mute: return "speaker.slash.fill"
        }
    }
}

struct DeckControls: View {
    let buttons: [DeckButton]
    @ObservedObject var connection: PadConnection
    let haptics: Bool
    let inRow: Bool
    var openNowPlaying: (() -> Void)? = nil
    @State private var pressCount = 0
    @ScaledMetric(relativeTo: .subheadline) private var shortcutTitleWidth: CGFloat = 208

    // Only join neighbors so a saved shortcut can split two media controls.
    private var rowGroups: [[DeckButton]] {
        var groups: [[DeckButton]] = []
        for button in buttons {
            if case .media(let key) = button, case .media(let previous)? = groups.last?.last,
               key.group == previous.group {
                groups[groups.count - 1].append(button)
            } else {
                groups.append([button])
            }
        }
        return groups
    }

    var body: some View {
        Group {
            if inRow {
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 8) {
                        if playbackGroupID == nil { nowPlayingCard }
                        ForEach(rowGroups, id: \.first?.id) { group in
                            if group.first?.id == playbackGroupID { nowPlayingCard }
                            HStack(spacing: 0) {
                                ForEach(group) { control($0) }
                            }
                            .padding(.horizontal, 2)
                            .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                        }
                    }
                    .buttonStyle(DeckRowPressStyle())
                }
                .scrollIndicators(.hidden)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("Deck row")
            } else if buttons.isEmpty {
                ContentUnavailableView("No controls", systemImage: "square.grid.2x2", description: Text("Tap Edit to add a media button or Mac shortcut."))
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 86), spacing: 8)], spacing: 8) {
                        ForEach(buttons) { control($0) }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: pressCount)
    }

    private var playbackGroupID: String? {
        buttons.first {
            if case .media(let key) = $0 { return key.group == .playback }
            return false
        }?.id
    }

    @ViewBuilder private var nowPlayingCard: some View {
        if let item = connection.nowPlaying, let openNowPlaying {
            Button(action: openNowPlaying) {
                NowPlayingCard(item: item, artwork: connection.nowPlayingArtwork)
            }
            .accessibilityIdentifier("Now Playing card")
        }
    }

    private func control(_ button: DeckButton) -> some View {
        let title = currentTitle(button)
        return Button {
            switch button {
            case .media(let key): connection.send(.media(key))
            case .shortcut(let shortcut): connection.send(.runShortcut(shortcut.id))
            }
            if haptics { pressCount += 1 }
        } label: {
            if inRow {
                HStack(spacing: 6) {
                    Image(systemName: button.symbol).font(.body.weight(.medium))
                    if case .shortcut = button {
                        Text(title)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                            .frame(maxWidth: shortcutTitleWidth)
                    }
                }
                .padding(.horizontal, 8)
                .frame(minWidth: 48, minHeight: 44)
                .contentShape(Rectangle())
            } else {
                VStack(spacing: 8) {
                    Image(systemName: button.symbol).font(.title3)
                    Text(title)
                        .font(.caption.weight(.medium))
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                }
                .padding(4)
                .frame(maxWidth: .infinity, minHeight: 68)
                .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .disabled(!connection.connected || isMissing(button))
        .accessibilityLabel(title)
    }

    private func currentTitle(_ button: DeckButton) -> String {
        if case .shortcut(let shortcut) = button {
            return connection.shortcuts.first { $0.id == shortcut.id }?.name ?? shortcut.name
        }
        return button.title
    }

    private func isMissing(_ button: DeckButton) -> Bool {
        if case .shortcut(let shortcut) = button {
            return !connection.shortcuts.contains { $0.id == shortcut.id }
        }
        return false
    }
}

private struct DeckRowPressStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.primary)
            .background(configuration.isPressed ? Color(uiColor: .secondarySystemFill) : .clear, in: Capsule())
            .opacity(isEnabled ? 1 : 0.4)
    }
}

struct DeckEditor: View {
    @Binding var buttons: [DeckButton]
    @ObservedObject var connection: PadConnection

    var body: some View {
        Form {
            Section("Media controls") {
                ForEach(MediaKey.allCases, id: \.rawValue) { key in
                    toggle(.media(key))
                }
            }
            Section {
                ForEach(connection.shortcuts) { shortcut in
                    toggle(.shortcut(shortcut))
                }
                if connection.shortcuts.isEmpty {
                    Text(connection.connected ? "Create a shortcut in the Shortcuts app on your Mac, then refresh." : "Connect to your Mac to load its shortcuts.")
                        .foregroundStyle(.secondary)
                }
                Button("Refresh shortcuts", systemImage: "arrow.clockwise") { connection.send(.listShortcuts) }
                    .disabled(!connection.connected)
            } header: {
                Text("Mac shortcuts")
            }
            let missing = buttons.filter { button in
                guard case .shortcut(let saved) = button else { return false }
                return !connection.shortcuts.contains { $0.id == saved.id }
            }
            if !missing.isEmpty {
                Section(connection.connected ? "Unavailable shortcuts" : "Saved shortcuts") {
                    ForEach(missing) { toggle($0) }
                }
            }
        }
        .navigationTitle("Edit controls")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func toggle(_ button: DeckButton) -> some View {
        Toggle(isOn: Binding(get: {
            buttons.contains { $0.id == button.id }
        }, set: { enabled in
            var updated = buttons.filter { $0.id != button.id }
            if enabled { updated.append(button) }
            buttons = updated
        })) {
            Label(button.title, systemImage: button.symbol)
        }
    }
}
