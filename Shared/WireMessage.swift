import Foundation

enum NavigationGesture: String, Codable, CaseIterable {
    case spaceLeft, spaceRight, missionControl, appExpose
    case back, forward, zoomIn, zoomOut
}

enum ScrollPhase: String, Codable {
    case began, changed, ended, cancelled
}

enum InputAction: Codable, Equatable {
    case move(dx: Double, dy: Double)
    case click(count: Int)
    case rightClick
    case dragBegin, dragEnd
    case scroll(dx: Double, dy: Double, phase: ScrollPhase? = nil)
    case gesture(NavigationGesture)
    case pencilDown(x: Double, y: Double)
    case pencilMove(x: Double, y: Double)
    case pencilUp, releaseAll
}

enum MediaKey: String, Codable, CaseIterable {
    case playPause, previous, next, volumeDown, volumeUp, mute
}

struct MacShortcut: Codable, Hashable, Identifiable {
    let id: String
    let name: String
}

enum WireMessage: Codable, Equatable {
    case input(InputAction)
    case media(MediaKey)
    case listShortcuts, runShortcut(String), shortcuts([MacShortcut])
    case welcome(aspectRatio: Double, supportsNavigationGestures: Bool? = nil)
    case notice(String)
    case ping, pong
}
