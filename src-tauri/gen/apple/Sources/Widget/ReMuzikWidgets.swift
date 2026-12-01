import AppIntents
import SwiftUI
import WidgetKit

struct NowPlayingEntry: TimelineEntry {
    let date: Date
    let snapshot: NowPlayingSnapshot?
    let artwork: UIImage?

    static var placeholder: NowPlayingEntry {
        NowPlayingEntry(
            date: Date(),
            snapshot: NowPlayingSnapshot(
                title: "Cơn Mưa Ngang Qua", artist: "Sơn Tùng M-TP", album: nil,
                duration: 234, position: 42, playing: true,
                updatedAt: Date().timeIntervalSince1970),
            artwork: nil)
    }
}

struct NowPlayingProvider: TimelineProvider {
    func placeholder(in context: Context) -> NowPlayingEntry { .placeholder }

    func getSnapshot(in context: Context, completion: @escaping (NowPlayingEntry) -> Void) {
        completion(context.isPreview ? .placeholder : currentEntry())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<NowPlayingEntry>) -> Void) {
        // One entry; the app reloads on every track/play-state change. The 15-minute refresh only
        // keeps a snapshot left behind by a killed app from claiming "playing" forever.
        completion(Timeline(entries: [currentEntry()], policy: .after(Date().addingTimeInterval(900))))
    }

    private func currentEntry() -> NowPlayingEntry {
        NowPlayingEntry(date: Date(), snapshot: WidgetStore.load(), artwork: WidgetStore.artworkImage())
    }
}

// MARK: - Building blocks

struct ArtworkView: View {
    let image: UIImage?
    var size: CGFloat = 44
    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                ZStack {
                    Color.white.opacity(0.12)
                    Image(systemName: "music.note")
                        .font(.system(size: size * 0.38))
                        .foregroundStyle(.white.opacity(0.7))
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.16, style: .continuous))
        .shadow(color: .black.opacity(0.35), radius: size * 0.06, y: size * 0.03)
    }
}

/// Title / artist (/ album). `alignment` follows the layout: leading beside a cover, centred under it.
struct TrackText: View {
    let snapshot: NowPlayingSnapshot?
    var titleSize: CGFloat = 16
    var titleLines: Int = 1
    var showAlbum = false
    var alignment: HorizontalAlignment = .leading

    var body: some View {
        VStack(alignment: alignment, spacing: 2) {
            Text(snapshot?.title ?? "ReMuzik")
                .font(.system(size: titleSize, weight: .bold))
                .lineLimit(titleLines)
                .minimumScaleFactor(0.85)
            Text(snapshot?.artist ?? "Nothing playing")
                .font(.system(size: max(titleSize * 0.78, 12), weight: .medium))
                .foregroundStyle(.white.opacity(0.7))
                .lineLimit(1)
            if showAlbum, let album = snapshot?.album, !album.isEmpty, album != snapshot?.title {
                Text(album)
                    .font(.system(size: max(titleSize * 0.7, 11)))
                    .foregroundStyle(.white.opacity(0.5))
                    .lineLimit(1)
            }
        }
    }
}

/// Counts on its own while playing; a frozen fill while paused.
struct ProgressBar: View {
    let snapshot: NowPlayingSnapshot
    var body: some View {
        if snapshot.playing, let range = snapshot.progressInterval() {
            ProgressView(timerInterval: range, countsDown: false) { EmptyView() } currentValueLabel: {
                EmptyView()
            }
            .progressViewStyle(.linear)
            .labelsHidden()
        } else {
            ProgressView(value: snapshot.positionAt(), total: max(snapshot.duration, 1))
                .progressViewStyle(.linear)
        }
    }
}

/// The progress bar with a little room below it; it counts by itself while playing.
struct ProgressWithTimes: View {
    let snapshot: NowPlayingSnapshot
    var body: some View {
        ProgressBar(snapshot: snapshot).tint(.white)
    }
}

struct ToggleButton: View {
    let playing: Bool
    var size: CGFloat = 17
    /// A filled disc behind the glyph: the primary control of a larger layout.
    var filled = false
    var body: some View {
        Button(intent: TogglePlayIntent()) {
            Image(systemName: playing ? "pause.fill" : "play.fill")
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(filled ? Color.black : Color.white)
                .frame(width: size * 2.3, height: size * 2.3)
                .background(filled ? Color.white : Color.white.opacity(0.14), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
    }
}

/// A secondary control: a glyph that dims when its mode is off and gets a dot under it when on.
struct IconButton<I: AppIntent>: View {
    let intent: I
    let symbol: String
    var size: CGFloat = 15
    /// `nil`: not a mode, always drawn at full strength.
    var active: Bool?

    var body: some View {
        Button(intent: intent) {
            VStack(spacing: 3) {
                Image(systemName: symbol)
                    .font(.system(size: size, weight: .semibold))
                    .foregroundStyle(.white.opacity(active == false ? 0.45 : 1))
                Circle()
                    .fill(.white)
                    .frame(width: 4, height: 4)
                    .opacity(active == true ? 1 : 0)
            }
            .frame(width: size * 2.4, height: size * 2.6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The transport row. Compact: shuffle · previous · play/pause · next · repeat. Extended adds a 15 s
/// jump either side of play/pause. Spaced evenly across the width it is given.
struct ControlRow: View {
    let snapshot: NowPlayingSnapshot?
    var extended = false
    var size: CGFloat = 15

    var body: some View {
        let playing = snapshot?.playing ?? false
        let repeatMode = snapshot?.repeatMode ?? 0
        HStack(spacing: 0) {
            IconButton(intent: ToggleShuffleIntent(), symbol: "shuffle", size: size * 0.9,
                       active: snapshot?.shuffle ?? false)
            Spacer(minLength: 0)
            IconButton(intent: PreviousTrackIntent(), symbol: "backward.fill", size: size)
            Spacer(minLength: 0)
            if extended {
                IconButton(intent: SeekBackIntent(), symbol: "gobackward.15", size: size * 0.95)
                Spacer(minLength: 0)
            }
            ToggleButton(playing: playing, size: size * 1.15, filled: true)
            Spacer(minLength: 0)
            if extended {
                IconButton(intent: SeekForwardIntent(), symbol: "goforward.15", size: size * 0.95)
                Spacer(minLength: 0)
            }
            IconButton(intent: NextTrackIntent(), symbol: "forward.fill", size: size)
            Spacer(minLength: 0)
            IconButton(intent: CycleRepeatIntent(), symbol: repeatMode == 2 ? "repeat.1" : "repeat",
                       size: size * 0.9, active: repeatMode != 0)
        }
    }
}

/// The widget's backdrop: a gradient in the cover's own colour, deepening to near-black.
struct WidgetBackdrop: View {
    let artwork: UIImage?
    var body: some View {
        let tint = artwork == nil ? Color(white: 0.16) : (WidgetStore.tint() ?? Color(white: 0.16))
        LinearGradient(
            colors: [tint, tint.opacity(0.55), .black.opacity(0.92)],
            startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay(Color.black.opacity(0.12))
    }
}

// MARK: - Home screen widget

/// What each size shows, so the layouts stay in proportion:
///  - small: cover + play/pause on top; title, artist and a thin progress below.
///  - medium: cover left; title, artist, progress with times and the full control row right.
///  - large: centred cover, title, artist, album, progress with times, large control row.
///  - extra large (iPad): big cover left; the large layout's information on the right.
struct NowPlayingWidgetView: View {
    @Environment(\.widgetFamily) var family
    let entry: NowPlayingEntry

    private var playing: Bool { entry.snapshot?.playing ?? false }

    var body: some View {
        Group {
            switch family {
            case .systemSmall: small
            case .systemLarge: large
            case .systemExtraLarge: extraLarge
            default: medium
            }
        }
        .foregroundStyle(.white)
        .containerBackground(for: .widget) { WidgetBackdrop(artwork: entry.artwork) }
        .widgetURL(URL(string: "remuzik://now-playing"))
    }

    /// Small: the cover and the play button, nothing else.
    private var small: some View {
        ZStack(alignment: .bottomTrailing) {
            ArtworkView(image: entry.artwork, size: 120)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if entry.snapshot != nil {
                ToggleButton(playing: playing, size: 14, filled: true)
                    .shadow(color: .black.opacity(0.4), radius: 4)
            }
        }
    }

    private var medium: some View {
        HStack(spacing: 14) {
            ArtworkView(image: entry.artwork, size: 118)
            VStack(alignment: .leading, spacing: 0) {
                TrackText(snapshot: entry.snapshot, titleSize: 17, titleLines: 2)
                Spacer(minLength: 6)
                if let s = entry.snapshot { ProgressWithTimes(snapshot: s) }
                Spacer(minLength: 4)
                ControlRow(snapshot: entry.snapshot, size: 13)
            }
        }
    }

    private var large: some View {
        VStack(spacing: 0) {
            ArtworkView(image: entry.artwork, size: 150)
            TrackText(snapshot: entry.snapshot, titleSize: 21, showAlbum: true, alignment: .center)
                .frame(maxWidth: .infinity)
                .multilineTextAlignment(.center)
                .padding(.top, 12)
            Spacer(minLength: 8)
            if let s = entry.snapshot { ProgressWithTimes(snapshot: s) }
            Spacer(minLength: 6)
            ControlRow(snapshot: entry.snapshot, extended: true, size: 17)
        }
    }

    private var extraLarge: some View {
        HStack(spacing: 28) {
            ArtworkView(image: entry.artwork, size: 250)
            VStack(alignment: .leading, spacing: 0) {
                Spacer(minLength: 0)
                TrackText(snapshot: entry.snapshot, titleSize: 30, titleLines: 2, showAlbum: true)
                Spacer(minLength: 16)
                if let s = entry.snapshot { ProgressWithTimes(snapshot: s) }
                Spacer(minLength: 10)
                ControlRow(snapshot: entry.snapshot, extended: true, size: 20)
                Spacer(minLength: 0)
            }
        }
    }
}

struct NowPlayingWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "ReMuzikNowPlaying", provider: NowPlayingProvider()) { entry in
            NowPlayingWidgetView(entry: entry)
        }
        .configurationDisplayName("Now Playing")
        .description("The track ReMuzik is playing, with playback controls.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge])
    }
}

// MARK: - Lock screen widgets

struct LockScreenWidgetView: View {
    @Environment(\.widgetFamily) var family
    let entry: NowPlayingEntry

    var body: some View {
        switch family {
        case .accessoryCircular:
            if let s = entry.snapshot, s.duration > 0 {
                Gauge(value: s.positionAt(), in: 0...s.duration) {
                    Image(systemName: "music.note")
                } currentValueLabel: {
                    Image(systemName: s.playing ? "pause.fill" : "play.fill")
                }
                .gaugeStyle(.accessoryCircular)
            } else {
                Gauge(value: 0, in: 0...1) {
                    Image(systemName: "music.note")
                } currentValueLabel: {
                    Image(systemName: "play.fill")
                }
                .gaugeStyle(.accessoryCircular)
            }
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 2) {
                Label(entry.snapshot?.title ?? "ReMuzik", systemImage: "music.note")
                    .font(.headline).lineLimit(1)
                Text(entry.snapshot?.artist ?? "Nothing playing")
                    .font(.caption).lineLimit(1)
                if let s = entry.snapshot { ProgressBar(snapshot: s) }
            }
        default:
            Label(
                entry.snapshot.map { "\($0.title) — \($0.artist)" } ?? "ReMuzik",
                systemImage: "music.note"
            )
            .lineLimit(1)
        }
    }
}

struct LockScreenWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "ReMuzikLockScreen", provider: NowPlayingProvider()) { entry in
            LockScreenWidgetView(entry: entry)
                .containerBackground(for: .widget) { Color.clear }
        }
        .configurationDisplayName("Now Playing")
        .description("ReMuzik on the lock screen.")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

// MARK: - Bundle

@main
struct ReMuzikWidgets: WidgetBundle {
    var body: some Widget {
        NowPlayingWidget()
        LockScreenWidget()
        MixesWidget()
        SongListWidget()
        if #available(iOS 18.0, *) {
            PlayPauseControl()
            NextTrackControl()
        }
    }
}
