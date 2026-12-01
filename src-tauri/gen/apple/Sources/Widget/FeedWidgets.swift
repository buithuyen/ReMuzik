import AppIntents
import SwiftUI
import WidgetKit

// MARK: - Shared pieces

struct FeedEntry: TimelineEntry {
    let date: Date
    let feed: Feed?
    var source: FeedSource = .quickPicks
}

/// A feed widget's backdrop: deep indigo to black, the same on every size so a set of them reads as one.
struct FeedBackdrop: View {
    var body: some View {
        LinearGradient(
            colors: [Color(red: 0.20, green: 0.14, blue: 0.42), Color(red: 0.07, green: 0.06, blue: 0.16), .black],
            startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

/// A cover that fills exactly the frame it is given and is clipped to it (the image alone would
/// size itself from its own aspect and spill past a non-square frame).
struct FeedCover: View {
    let item: FeedItem
    var cornerRadius: CGFloat = 10
    var body: some View {
        Color.white.opacity(0.12)
            .overlay {
                if let image = FeedStore.image(named: item.thumb) {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: item.kind == "song" ? "music.note" : "square.stack.fill")
                        .foregroundStyle(.white.opacity(0.6))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

struct FeedHeader: View {
    let title: String
    var symbol = "sparkles"
    var feed: Feed?

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 13, weight: .semibold))
            Text(title).font(.system(size: 15, weight: .bold)).lineLimit(1)
            Spacer(minLength: 0)
            if let feed, feed.age > 12 * 3600 {
                Text("Open ReMuzik to refresh")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.white.opacity(0.5))
            }
        }
        .foregroundStyle(.white)
    }
}

struct FeedEmpty: View {
    let message: String
    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "music.note.list").font(.system(size: 22))
            Text(message).font(.system(size: 12, weight: .medium)).multilineTextAlignment(.center)
        }
        .foregroundStyle(.white.opacity(0.7))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Mixed for you (medium)

struct MixesProvider: TimelineProvider {
    func placeholder(in context: Context) -> FeedEntry { FeedEntry(date: Date(), feed: FeedStore.sample) }

    func getSnapshot(in context: Context, completion: @escaping (FeedEntry) -> Void) {
        completion(FeedEntry(date: Date(), feed: context.isPreview ? FeedStore.sample : FeedStore.load()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<FeedEntry>) -> Void) {
        let entry = FeedEntry(date: Date(), feed: FeedStore.load())
        completion(Timeline(entries: [entry], policy: .after(Date().addingTimeInterval(1800))))
    }
}

struct MixesWidgetView: View {
    let entry: FeedEntry

    var body: some View {
        let list = entry.feed?.lists[FeedKey.mixes]
        VStack(alignment: .leading, spacing: 8) {
            FeedHeader(title: list?.title ?? "Mixed for you", symbol: "wand.and.stars", feed: entry.feed)
            if let items = list?.items, !items.isEmpty {
                HStack(alignment: .top, spacing: 10) {
                    ForEach(items.prefix(3)) { item in
                        Button(intent: PlayItemIntent(kind: item.kind, id: item.id, name: item.title)) {
                            VStack(alignment: .leading, spacing: 3) {
                                FeedCover(item: item)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 64)
                                Text(item.title)
                                    .font(.system(size: 12, weight: .semibold)).lineLimit(1)
                                Text(item.subtitle)
                                    .font(.system(size: 10)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                            }
                            .foregroundStyle(.white)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            } else {
                FeedEmpty(message: "Open ReMuzik and sign in to see your mixes here.")
            }
        }
        .containerBackground(for: .widget) { FeedBackdrop() }
    }
}

struct MixesWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "ReMuzikMixes", provider: MixesProvider()) { entry in
            MixesWidgetView(entry: entry)
        }
        .configurationDisplayName("Mixed for you")
        .description("Your mixes, one tap to play.")
        .supportedFamilies([.systemMedium])
    }
}

// MARK: - Song list (large, configurable)

enum FeedSource: String, AppEnum {
    case quickPicks, trending, newReleases, liked, recent, mixes

    static var typeDisplayRepresentation: TypeDisplayRepresentation { "List" }
    static var caseDisplayRepresentations: [FeedSource: DisplayRepresentation] {
        [
            .quickPicks: "Quick picks",
            .trending: "Trending",
            .newReleases: "New releases",
            .liked: "Liked songs",
            .recent: "Listen again",
            .mixes: "Mixed for you",
        ]
    }

    var key: String {
        switch self {
        case .quickPicks: return FeedKey.quickPicks
        case .trending: return FeedKey.trending
        case .newReleases: return FeedKey.newReleases
        case .liked: return FeedKey.liked
        case .recent: return FeedKey.recent
        case .mixes: return FeedKey.mixes
        }
    }

    var symbol: String {
        switch self {
        case .quickPicks: return "bolt.fill"
        case .trending: return "chart.line.uptrend.xyaxis"
        case .newReleases: return "sparkles"
        case .liked: return "heart.fill"
        case .recent: return "clock.arrow.circlepath"
        case .mixes: return "wand.and.stars"
        }
    }
}

struct SongListIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Song list"
    static var description = IntentDescription("Choose which list the widget shows.")

    @Parameter(title: "List", default: .quickPicks)
    var source: FeedSource
}

struct SongListProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> FeedEntry { FeedEntry(date: Date(), feed: FeedStore.sample) }

    func snapshot(for configuration: SongListIntent, in context: Context) async -> FeedEntry {
        FeedEntry(date: Date(), feed: context.isPreview ? FeedStore.sample : FeedStore.load(),
                  source: configuration.source)
    }

    func timeline(for configuration: SongListIntent, in context: Context) async -> Timeline<FeedEntry> {
        let entry = FeedEntry(date: Date(), feed: FeedStore.load(), source: configuration.source)
        return Timeline(entries: [entry], policy: .after(Date().addingTimeInterval(1800)))
    }
}

struct SongListWidgetView: View {
    let entry: FeedEntry

    var body: some View {
        let list = entry.feed?.lists[entry.source.key]
        VStack(alignment: .leading, spacing: 8) {
            FeedHeader(title: list?.title ?? "ReMuzik", symbol: entry.source.symbol, feed: entry.feed)
            if let items = list?.items, !items.isEmpty {
                VStack(spacing: 2) {
                    ForEach(items.prefix(6)) { item in
                        Button(intent: PlayItemIntent(kind: item.kind, id: item.id, name: item.title)) {
                            HStack(spacing: 10) {
                                FeedCover(item: item, cornerRadius: 7)
                                    .frame(width: 44, height: 44)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                                    Text(item.subtitle)
                                        .font(.system(size: 12)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "play.fill")
                                    .font(.system(size: 11, weight: .bold))
                                    .frame(width: 28, height: 28)
                                    .background(.white.opacity(0.14), in: Circle())
                            }
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity, minHeight: 50)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                Spacer(minLength: 0)
            } else {
                FeedEmpty(message: "Nothing here yet. Open ReMuzik so it can load this list.")
            }
        }
        .containerBackground(for: .widget) { FeedBackdrop() }
    }
}

struct SongListWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "ReMuzikSongList", intent: SongListIntent.self, provider: SongListProvider()) { entry in
            SongListWidgetView(entry: entry)
        }
        .configurationDisplayName("Song list")
        .description("Quick picks, trending, new releases, liked songs or what you played lately. Long-press, Edit Widget to choose.")
        .supportedFamilies([.systemLarge])
    }
}

#Preview("Mixes", as: .systemMedium) {
    MixesWidget()
} timeline: {
    FeedEntry(date: Date(), feed: FeedStore.sample)
}

#Preview("Song list", as: .systemLarge) {
    SongListWidget()
} timeline: {
    FeedEntry(date: Date(), feed: FeedStore.sample, source: .quickPicks)
}
