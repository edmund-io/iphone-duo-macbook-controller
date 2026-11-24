import SwiftUI

private struct NowPlayingArtwork: View {
    let item: NowPlayingItem
    let data: Data?
    let size: CGFloat
    @State private var image: UIImage?
    @State private var decodedID: String?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size > 50 ? 16 : 6)
                .fill(Color(uiColor: .secondarySystemFill))
            if let image, data != nil, decodedID == item.artworkID {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                Image(systemName: item.source.localizedCaseInsensitiveContains("chrome") ? "play.rectangle" : "music.note")
                    .resizable().scaledToFit().frame(width: size * 0.42, height: size * 0.42)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size > 50 ? 16 : 6))
        .accessibilityHidden(true)
        .task(id: data) {
            image = nil
            decodedID = nil
            guard let data, let id = item.artworkID, let source = UIImage(data: data) else { return }
            let decoded = await source.byPreparingForDisplay() ?? source
            guard !Task.isCancelled else { return }
            decodedID = id
            image = decoded
        }
    }
}

/// Fixed row height leaves both the trackpad and the shared window their full working height.
struct NowPlayingCard: View {
    let item: NowPlayingItem
    let artwork: Data?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: 8) {
            NowPlayingArtwork(item: item, data: artwork, size: 34)
            if !typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title).font(.subheadline.weight(.semibold))
                    Text(item.subtitle ?? item.source).font(.caption).foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .frame(maxWidth: 162, alignment: .leading)
            }
        }
        .padding(.horizontal, 6)
        .frame(minWidth: 44, minHeight: 44, maxHeight: 44)
        .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 11))
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(["Now playing", item.title, item.subtitle, item.source].compactMap { $0 }.joined(separator: ", "))
        .accessibilityValue(item.playing ? "Playing" : "Paused")
        .accessibilityHint("Opens playback details")
    }
}

struct NowPlayingDetails: View {
    @ObservedObject var connection: PadConnection

    var body: some View {
        Group {
            if let item = connection.nowPlaying {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        ViewThatFits(in: .horizontal) {
                            NowPlayingArtwork(item: item, data: connection.nowPlayingArtwork, size: 240)
                            NowPlayingArtwork(item: item, data: connection.nowPlayingArtwork, size: 160)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.title)
                                .font(.title2.bold()).fixedSize(horizontal: false, vertical: true)
                            if let subtitle = item.subtitle {
                                Text(subtitle).font(.headline).foregroundStyle(.secondary)
                            }
                        }
                        Label(item.source, systemImage: item.playing ? "waveform" : "pause.fill")
                            .font(.subheadline)
                            .accessibilityValue(item.playing ? "Playing" : "Paused")
                        if let elapsed = item.elapsed, elapsed.isFinite {
                            TimelineView(.animation(minimumInterval: 1, paused: !item.playing)) { context in
                                let advance = item.playing ? max(0, context.date.timeIntervalSince(connection.nowPlayingUpdated)) * (item.rate ?? 1) : 0
                                let position = max(0, elapsed + advance)
                                if let duration = item.duration, duration.isFinite, duration > 0 {
                                    let bounded = min(position, duration)
                                    VStack(spacing: 6) {
                                        ProgressView(value: bounded, total: duration)
                                            .accessibilityLabel("Playback progress")
                                        HStack {
                                            Text(timestamp(bounded))
                                            Spacer()
                                            Text(timestamp(duration))
                                        }
                                    }
                                } else {
                                    Text(timestamp(position)).accessibilityLabel("Elapsed time " + timestamp(position))
                                }
                            }
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: 420, alignment: .leading)
                    .padding(20)
                    .frame(maxWidth: .infinity)
                }
            } else {
                ContentUnavailableView("Nothing playing", systemImage: "music.note")
            }
        }
        .accessibilityIdentifier("Now Playing details")
        .navigationTitle("Now playing")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func timestamp(_ seconds: Double) -> String {
        let safe = seconds.isFinite ? max(0, min(seconds.rounded(.down), 315_360_000)) : 0
        let duration = Duration.seconds(safe)
        if safe >= 3600 { return duration.formatted(.time(pattern: .hourMinuteSecond)) }
        return duration.formatted(.time(pattern: .minuteSecond))
    }
}
