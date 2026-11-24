import AppKit
import Foundation

@main
enum NowPlayingObserverTests {
    private static let pixels = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+X1V8AAAAASUVORK5CYII=")!

    static func main() {
        if CommandLine.arguments.dropFirst().first == "stream" { sendFixtures(); return }
        let start = Date(timeIntervalSince1970: 110)
        var payload: [String: Any] = ["bundleIdentifier": "com.spotify.client", "title": " Test track ",
                                      "artist": "Artist", "playing": true, "durationMicros": 60_000_000,
                                      "elapsedTimeMicros": 10_000_000, "timestampEpochMicros": 100_000_000]
        precondition(PlaybackSnapshot(payload)?.item(at: start, artworkID: nil).elapsed == 20)
        payload["playbackRate"] = 1.5
        precondition(PlaybackSnapshot(payload)?.item(at: start, artworkID: nil).elapsed == 25)
        payload["playing"] = false
        precondition(PlaybackSnapshot(payload)?.item(at: start, artworkID: nil).elapsed == 10)
        payload["title"] = " "
        precondition(PlaybackSnapshot(payload) == nil)
        let live = PlaybackSnapshot(["title": "Live", "bundleIdentifier": "com.google.Chrome", "playing": true,
                                     "durationMicros": 0, "elapsedTimeMicros": -1])
        precondition(live?.source == "Chrome" && live?.duration == nil && live?.elapsed == nil)
        let valid = "https://i.scdn.co/image/test"
        precondition(NowPlayingObserver.permittedArtworkURL(valid, player: "com.spotify.client") != nil)
        precondition(NowPlayingObserver.permittedArtworkURL(valid, player: "com.google.Chrome") == nil)
        for rejected in ["http://i.scdn.co/test", "https://i.scdn.co.attacker.example/test", "https://i.scdn.co:8443/test",
                         "file:///tmp/cover.jpg", "https://user@i.scdn.co/a"] {
            precondition(NowPlayingObserver.permittedArtworkURL(rejected, player: "com.spotify.client") == nil)
        }
        precondition(NowPlayingObserver.permittedArtworkURL("https://i.ytimg.com/vi/test/cover.jpg", player: "com.google.Chrome") != nil)
        precondition(NowPlayingObserver.thumbnail(Data("not an image".utf8)) == nil)
        let jpeg = NowPlayingObserver.thumbnail(pixels)
        precondition(jpeg?.prefix(2) == Data([0xff, 0xd8]) && jpeg!.count <= NowPlayingItem.maxArtworkBytes)

        // Finder is available independently of the user's chosen media players.
        let finderIcon = NowPlayingObserver.playerIcon("com.apple.finder")
        precondition(finderIcon?.starts(with: [0x89, 0x50, 0x4e, 0x47]) == true && finderIcon!.count <= NowPlayingItem.maxArtworkBytes)
        precondition(NowPlayingObserver.playerIcon("test.uninstalled.controller-player") == nil)

        let completed = DispatchSemaphore(value: 0)
        var messages: [WireMessage] = []
        var downloads: [URL] = []
        var lastItem: NowPlayingItem?
        let reader = NowPlayingObserver(binary: URL(fileURLWithPath: CommandLine.arguments[0]), download: { url, complete in
            downloads.append(url)
            complete(pixels)
            return {}
        }, send: { message in
            messages.append(message)
            if case let .nowPlaying(item) = message { lastItem = item }
            if case let .nowPlayingArtwork(_, image) = message, lastItem?.title == "Remote cover", image == jpeg {
                completed.signal()
            }
        }, failed: { _ in completed.signal() })
        reader.start()
        precondition(completed.wait(timeout: .now() + 8) == .success)
        reader.stop()
        let states: [NowPlayingItem?] = messages.compactMap { message -> NowPlayingItem?? in
            guard case let .nowPlaying(item) = message else { return nil }
            return .some(item)
        }
        precondition(states.count == 8)
        let delivered = Dictionary(messages.compactMap { message -> (String, Data)? in
            if case let .nowPlayingArtwork(id, data) = message { return (id, data) }
            return nil
        }, uniquingKeysWith: { first, second in precondition(first == second); return first })
        func artwork(_ state: NowPlayingItem?) -> Data? { state?.artworkID.flatMap { delivered[$0] } }
        precondition(states[0]?.title == "Fixture" && states[0]?.source == "Spotify" && states[0]?.playing == true)
        precondition(artwork(states[0]) == jpeg && states[1]?.artworkID == states[0]?.artworkID)
        precondition(states[1]?.playing == false && states[1]?.elapsed == 3)
        // The full snapshot withdraws the embedded cover on the same identity.
        let spotifyIcon = NowPlayingObserver.playerIcon("com.spotify.client")
        precondition(states[2]?.title == "Fixture" && artwork(states[2]) == spotifyIcon)
        precondition(states[3]?.source == "Chrome" && states[3]?.duration == nil)
        precondition(artwork(states[3]) == NowPlayingObserver.playerIcon("com.google.Chrome"))
        precondition(states[4]?.title == "Unknown" && states[4]?.artworkID == nil && states[5] == nil)
        // With broken embedded art, show the player icon and then the permitted source image.
        precondition(states[6]?.title == "Remote cover" && artwork(states[6]) == spotifyIcon)
        precondition(states[7]?.title == "Remote cover" && artwork(states[7]) == jpeg)
        precondition(downloads.map(\.absoluteString) == [valid])

        let missing = DispatchSemaphore(value: 0)
        let absent = NowPlayingObserver(binary: nil, send: { _ in fatalError() }, failed: { hint in
            precondition(hint.contains("brew install media-control")); missing.signal()
        })
        absent.start()
        precondition(missing.wait(timeout: .now() + 2) == .success)
        print("Now Playing helper, source switching, timeline, artwork and compatibility checks passed.")
    }

    private static func sendFixtures() {
        func frame(_ fields: [String: Any]) {
            let encoded = try! JSONSerialization.data(withJSONObject: ["type": "data", "diff": false, "payload": fields])
            FileHandle.standardOutput.write(encoded.prefix(9))
            FileHandle.standardOutput.write(encoded.dropFirst(9) + Data([10]))
        }
        var spotify: [String: Any] = ["title": "Fixture", "artist": "Test artist", "playing": true,
                                     "bundleIdentifier": "com.spotify.client", "artworkData": pixels.base64EncodedString(),
                                     "artworkURL": "https://i.scdn.co/image/already-embedded"]
        frame(spotify)
        frame(spotify)
        spotify["playing"] = false
        spotify["elapsedTimeMicros"] = 3_000_000
        frame(spotify)
        spotify["artworkData"] = nil
        spotify["artworkURL"] = nil
        frame(spotify)
        spotify["artworkData"] = Data("invalid pixels".utf8).base64EncodedString()
        frame(spotify)
        frame(["title": "Live", "playing": true, "bundleIdentifier": "com.google.Chrome"])
        frame(["title": "Unknown", "bundleIdentifier": "test.uninstalled.controller-player"])
        frame([:])
        spotify["title"] = "Remote cover"
        spotify["artworkURL"] = "https://i.scdn.co/image/test"
        frame(spotify)
        // The parent stops this fake helper when the last image arrives.
        Thread.sleep(forTimeInterval: 12)
    }
}
