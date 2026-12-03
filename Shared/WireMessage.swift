import Foundation

enum NavigationGesture: String, Codable, CaseIterable {
    case spaceLeft, spaceRight, missionControl, appExpose
    case back, forward, zoomIn, zoomOut
}

enum ScrollPhase: String, Codable {
    case began, changed, ended, cancelled
}

enum EditingKey: String, Codable, CaseIterable {
    case backspace, returnKey, tab, escape, left, right, up, down
}

enum InputAction: Codable, Equatable {
    case move(dx: Double, dy: Double)
    case click(count: Int)
    case rightClick
    case dragBegin, dragEnd
    case scroll(dx: Double, dy: Double, phase: ScrollPhase? = nil)
    case gesture(NavigationGesture)
    case insertText(String)
    case editingKey(EditingKey)
    case pencilDown(x: Double, y: Double)
    case pencilMove(x: Double, y: Double)
    case windowPencilDown(revision: UInt64, x: Double, y: Double)
    case windowPencilMove(revision: UInt64, x: Double, y: Double)
    case pencilUp, releaseAll
}

enum MediaKey: String, Codable, CaseIterable {
    case playPause, previous, next, volumeDown, volumeUp, mute
}

struct MacShortcut: Codable, Hashable, Identifiable {
    let id: String
    let name: String
}

struct NowPlayingItem: Codable, Equatable {
    static let maxArtworkBytes = 32 * 1024

    let title: String
    let subtitle: String?
    let source: String
    let duration: Double?
    let elapsed: Double?
    let playing: Bool
    let rate: Double?
    let artworkID: String?
}

enum WireMessage: Codable, Equatable {
    case input(InputAction)
    case media(MediaKey)
    case listShortcuts, runShortcut(String), shortcuts([MacShortcut])
    case welcome(aspectRatio: Double, supportsNavigationGestures: Bool? = nil, supportsBluetoothAssist: Bool? = nil,
                 supportsWindowCanvas: Bool? = nil, supportsNowPlaying: Bool? = nil, supportsKeyboard: Bool? = nil)
    case subscribeNowPlaying
    case nowPlaying(NowPlayingItem?)
    case nowPlayingArtwork(id: String, data: Data)
    case requestCanvas(id: UUID), stopCanvas(id: UUID)
    case canvasOffer(id: UUID, port: UInt16, key: Data, generation: UUID)
    case canvasVideoLost(id: UUID, generation: UUID)
    case canvasStatus(id: UUID, message: String, ended: Bool, clearFrame: Bool = false, minimumRevision: UInt64? = nil)
    case startBluetoothAssist
    case bluetoothOffer(service: UUID, key: Data)
    case bluetoothState(service: UUID, active: Bool)
    case numberedControl(sequence: UInt64, control: SessionControl)
    case notice(String)
    case ping, pong
}

/// All phone controls share a sequence so a later pointer sample cannot pass a click or gesture boundary.
enum SessionControl: Codable, Equatable {
    case input(InputAction)
    case media(MediaKey)
    case listShortcuts
    case runShortcut(String)

    init?(message: WireMessage) {
        switch message {
        case let .input(action): self = .input(action)
        case let .media(key): self = .media(key)
        case .listShortcuts: self = .listShortcuts
        case let .runShortcut(id): self = .runShortcut(id)
        default: return nil
        }
    }

    var message: WireMessage {
        switch self {
        case let .input(action): return .input(action)
        case let .media(key): return .media(key)
        case .listShortcuts: return .listShortcuts
        case let .runShortcut(id): return .runShortcut(id)
        }
    }
}
