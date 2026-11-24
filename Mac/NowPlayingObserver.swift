import AppKit
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A new observer is created for each subscribed receiver session. Parsing and image work
/// stay on its own queue. The receiver checks the session again before forwarding an update.
final class NowPlayingObserver: @unchecked Sendable {
    static var executable: URL? {
        ["/opt/homebrew/bin/media-control", "/usr/local/bin/media-control"]
            .first(where: FileManager.default.isExecutableFile(atPath:))
            .map { URL(fileURLWithPath: $0) }
    }
    static let setupHint = "Install media-control with Homebrew (brew install media-control), then retry sharing."

    private let queue = DispatchQueue(label: "io.edmund.iphone-duo-macbook-controller.nowplaying", qos: .utility)
    private let binary: URL?
    private let send: (WireMessage) -> Void
    private let failed: (String) -> Void
    private var process: Process?
    private var reader: DispatchSourceRead?
    private var buffer = Data()
    private var droppingLine = false
    private var snapshot: PlaybackSnapshot?
    private var artwork: Data?
    private var artHash: SHA256.Digest?
    private var artworkID: String?
    private var requestedURL: URL?
    typealias Download = (URL, @escaping @Sendable (Data?) -> Void) -> (() -> Void)
    private let download: Download
    private var cancelRequest: (() -> Void)?
    private var requestID: UUID?
    private var iconBundle: String?
    private var icon: Data?

    init(binary: URL? = NowPlayingObserver.executable,
         download: @escaping Download = { url, complete in
             let task = ArtworkDownload(url: url, complete: complete)
             task.start()
             return task.cancel
         },
         send: @escaping (WireMessage) -> Void, failed: @escaping (String) -> Void) {
        self.binary = binary
        self.download = download
        self.send = send
        self.failed = failed
    }

    func start() {
        queue.async { [self] in
            guard self.process == nil else { return }
            guard let binary else { self.failed(Self.setupHint); return }
            let process = Process()
            let output = Pipe()
            process.executableURL = binary
            process.arguments = ["stream", "--micros", "--no-diff", "--debounce=60"]
            process.standardOutput = output
            process.standardInput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do { try process.run() } catch { self.failed(Self.setupHint); return }
            self.process = process
            let handle = output.fileHandleForReading
            let fd = handle.fileDescriptor
            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: self.queue)
            self.reader = source
            source.setEventHandler { [weak self] in
                guard let self, self.process === process else { return }
                // The dispatch source reports the number of bytes available; avoid a
                // blocking read waiting for an entire buffer when a title alone changed.
                let count = min(max(1, Int(source.data)), 64 * 1024)
                if let data = try? handle.read(upToCount: count), !data.isEmpty {
                    self.consume(data)
                } else {
                    self.close()
                    self.failed("The Now Playing helper stopped. Check media-control and retry sharing.")
                }
            }
            source.setCancelHandler { try? handle.close() }
            source.resume()
        }
    }

    func stop() { queue.async { self.close() } }

    private func close() {
        reader?.cancel()
        reader = nil
        if let process, process.isRunning { process.terminate() }
        process = nil
        buffer.removeAll()
        droppingLine = false
        clearItem()
    }

    private func clearItem() {
        cancelDownload()
        snapshot = nil
        artwork = nil
        artHash = nil
        artworkID = nil
    }

    // Artwork is base64 inside NDJSON. Bound malformed lines before decoding them.
    private func consume(_ chunk: Data) {
        var start = chunk.startIndex
        while start < chunk.endIndex {
            let end = chunk[start...].firstIndex(of: 10) ?? chunk.endIndex
            if !droppingLine {
                if buffer.count + chunk.distance(from: start, to: end) <= 12 * 1024 * 1024 {
                    buffer.append(contentsOf: chunk[start..<end])
                } else {
                    buffer.removeAll()
                    droppingLine = true
                    clearItem()
                    send(.nowPlaying(nil))
                }
            }
            guard end < chunk.endIndex else { break }
            if !droppingLine, !buffer.isEmpty { accept(line: buffer) }
            buffer.removeAll(keepingCapacity: false)
            droppingLine = false
            start = chunk.index(after: end)
        }
    }

    private func accept(line: Data) {
        guard let event = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              event["type"] as? String == "data", event["diff"] as? Bool != true else { return }
        guard let payload = event["payload"] as? [String: Any], let next = PlaybackSnapshot(payload) else {
            if snapshot != nil { clearItem(); send(.nowPlaying(nil)) }
            return
        }
        let previous = snapshot
        let previousArt = artworkID
        if previous?.identity != next.identity { clearItem() }
        snapshot = next
        let embedded = (payload["artworkData"] as? String).flatMap { Data(base64Encoded: $0) }
        if let embedded, !embedded.isEmpty, updateArtwork(embedded) {
            cancelDownload()
        } else if let url = Self.permittedArtworkURL(payload["artworkURL"] as? String ?? payload["artworkURLString"] as? String,
                                                     player: next.bundle) {
            if url != requestedURL {
                cancelDownload()
                showPlayerIcon(next.bundle)
                requestedURL = url
                let id = UUID()
                requestID = id
                cancelRequest = download(url) { [weak self] data in
                    guard let self else { return }
                    self.queue.async {
                        guard self.requestID == id else { return }
                        self.cancelRequest = nil
                        let previousID = self.artworkID
                        if let data, self.updateArtwork(data), previousID != self.artworkID {
                            self.publish(includeArtwork: true)
                        }
                    }
                }
            }
        } else {
            // A full snapshot without artwork also withdraws older art on the same track.
            cancelDownload()
            showPlayerIcon(next.bundle)
        }
        if previous != next || previousArt != artworkID { publish(includeArtwork: previousArt != artworkID) }
    }

    private func cancelDownload() {
        cancelRequest?()
        cancelRequest = nil
        requestID = nil
        requestedURL = nil
    }

    private func showPlayerIcon(_ bundle: String) {
        if bundle != iconBundle {
            iconBundle = bundle
            icon = Self.playerIcon(bundle)
        }
        artHash = nil
        setThumbnail(icon)
    }

    static func playerIcon(_ bundle: String) -> Data? {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle),
              let bytes = NSWorkspace.shared.icon(forFile: app.path).tiffRepresentation else { return nil }
        return thumbnail(bytes, format: .png)
    }

    private func updateArtwork(_ data: Data) -> Bool {
        let hash = SHA256.hash(data: data)
        if artHash == hash { return true }
        guard let image = Self.thumbnail(data) else { return false }
        artHash = hash
        setThumbnail(image)
        return true
    }

    private func setThumbnail(_ image: Data?) {
        guard image != artwork else { return }
        artwork = image
        artworkID = image.map { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() }
    }

    private func publish(includeArtwork: Bool) {
        guard let snapshot else { return }
        send(.nowPlaying(snapshot.item(at: Date(), artworkID: artworkID)))
        if includeArtwork, let artwork, let artworkID { send(.nowPlayingArtwork(id: artworkID, data: artwork)) }
    }

    static func thumbnail(_ bytes: Data, format: UTType = .jpeg) -> Data? {
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let fields = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = fields[kCGImagePropertyPixelWidth] as? Int,
              let height = fields[kCGImagePropertyPixelHeight] as? Int,
              (1...16_384).contains(width), (1...16_384).contains(height), width * height <= 64_000_000 else { return nil }
        for size in (format == .png ? [128, 96, 64] : [256, 144]) {
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                             kCGImageSourceCreateThumbnailWithTransform: true,
                                             kCGImageSourceThumbnailMaxPixelSize: size]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            let result = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(result, format.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.72] as CFDictionary)
            if CGImageDestinationFinalize(dest), result.length > 0, result.length <= NowPlayingItem.maxArtworkBytes { return result as Data }
        }
        return nil
    }

    static func permittedArtworkURL(_ string: String?, player: String) -> URL? {
        guard let string, string.utf8.count <= 2048, let url = URL(string: string),
              url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443, let host = url.host?.lowercased() else { return nil }
        let domains: [String]
        switch player {
        case "com.spotify.client": domains = ["scdn.co", "spotifycdn.com", "spotifycdn.net"]
        case "com.google.Chrome", "com.apple.Safari": domains = ["ytimg.com", "yt3.ggpht.com", "yt3.googleusercontent.com"]
        default: return nil
        }
        return domains.contains { host == $0 || host.hasSuffix("." + $0) } ? url : nil
    }
}

struct PlaybackSnapshot: Equatable {
    let bundle: String
    let identity: [String]
    let title: String
    let subtitle: String?
    let source: String
    let duration: Double?
    let elapsed: Double?
    let stamp: Double?
    let rate: Double?
    let playing: Bool

    init?(_ fields: [String: Any]) {
        func string(_ key: String) -> String? {
            guard let text = fields[key] as? String else { return nil }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : String(trimmed.prefix(512))
        }
        func number(_ key: String) -> Double? {
            guard let value = fields[key] as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
                  value.doubleValue.isFinite, value.doubleValue >= 0 else { return nil }
            return value.doubleValue
        }
        guard let bundle = string("bundleIdentifier"), let title = string("title") else { return nil }
        self.bundle = bundle
        self.title = title
        subtitle = string("artist") ?? string("album")
        identity = [bundle, string("contentItemIdentifier") ?? "", title, subtitle ?? "", string("album") ?? ""]
        switch bundle {
        case "com.spotify.client": source = "Spotify"
        case "com.google.Chrome": source = "Chrome"
        case "com.apple.Safari": source = "Safari"
        case "com.apple.Music": source = "Music"
        default: source = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first?.localizedName ?? "Mac"
        }
        duration = number("durationMicros").flatMap { $0 > 0 ? $0 / 1_000_000 : nil }
        elapsed = number("elapsedTimeMicros").map { $0 / 1_000_000 }
        stamp = number("timestampEpochMicros").map { $0 / 1_000_000 }
        rate = number("playbackRate").flatMap { $0 > 0 && $0 <= 32 ? $0 : nil }
        playing = fields["playing"] as? Bool ?? (rate != nil)
    }

    func item(at date: Date, artworkID: String?) -> NowPlayingItem {
        let position = elapsed.map { elapsed in
            let advance = playing ? max(0, date.timeIntervalSince1970 - (stamp ?? date.timeIntervalSince1970)) * (rate ?? 1) : 0
            return min(duration ?? .greatestFiniteMagnitude, elapsed + advance)
        }
        return NowPlayingItem(title: title, subtitle: subtitle, source: source, duration: duration,
                              elapsed: position, playing: playing, rate: rate, artworkID: artworkID)
    }
}

/// External artwork is optional. Accept a single HTTPS image response with a byte
/// limit, without cookies, cached data, referrers, or redirected requests.
private final class ArtworkDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let url: URL
    private let complete: @Sendable (Data?) -> Void
    private let byteLimit = 4 * 1024 * 1024
    private var bytes = Data()
    private var session: URLSession?
    init(url: URL, complete: @escaping @Sendable (Data?) -> Void) { self.url = url; self.complete = complete }

    func start() {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 6
        config.timeoutIntervalForResource = 8
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        self.session = session
        session.dataTask(with: url).resume()
        session.finishTasksAndInvalidate()
    }

    func cancel() { session?.invalidateAndCancel() }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let allowed = (response as? HTTPURLResponse)?.statusCode == 200 && response.mimeType?.hasPrefix("image/") == true &&
                      response.expectedContentLength <= Int64(byteLimit)
        completionHandler(allowed ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        if bytes.count + data.count <= byteLimit { bytes.append(data) }
        else { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        complete(error == nil && !bytes.isEmpty ? bytes : nil)
    }
}
