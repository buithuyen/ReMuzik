import Foundation
import UIKit

/// The widget feed the app writes (`src-tauri/src/widgetfeed.rs`): lists of cards/rows with their
/// covers as small files, all in the App Group container under `feed/`.
struct FeedItem: Codable, Identifiable, Hashable {
    /// `song` | `playlist` | `album` | `artist`, as the app's `BrowseItem.kind` says.
    var kind: String
    var id: String
    var title: String
    var subtitle: String
    /// File name of the cover inside `feed/`; absent when it could not be downloaded.
    var thumb: String?
}

struct FeedList: Codable, Hashable {
    var title: String
    var items: [FeedItem]
}

struct Feed: Codable, Hashable {
    /// Unix seconds when the app wrote it. The extension cannot refresh it, so a widget can tell
    /// how old what it shows is.
    var updatedAt: Double
    var lists: [String: FeedList]

    var age: TimeInterval { Date().timeIntervalSince1970 - updatedAt }
}

/// The lists a "Song list" widget can show, and the key each has in the feed.
enum FeedKey {
    static let mixes = "mixes"
    static let quickPicks = "quick_picks"
    static let trending = "trending"
    static let newReleases = "new_releases"
    static let liked = "liked"
    static let recent = "recent"
}

enum FeedStore {
    static var directory: URL? { WidgetStore.container?.appendingPathComponent("feed") }

    static func load() -> Feed? {
        guard let url = directory?.appendingPathComponent("feed.json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Feed.self, from: data)
    }

    static func image(named name: String?) -> UIImage? {
        guard let name, let url = directory?.appendingPathComponent(name),
              let data = try? Data(contentsOf: url) else { return nil }
        return UIImage(data: data)
    }

    /// A feed for previews and the widget gallery.
    static var sample: Feed {
        func item(_ n: Int, _ kind: String = "song") -> FeedItem {
            FeedItem(kind: kind, id: "sample\(n)", title: ["Anh Vội Quên", "My Supermix", "Lo Người Ướt Áo", "Cơn Mưa Ngang Qua", "Chúng Ta Của Sau Này", "Hãy Trao Cho Anh"][n % 6],
                     subtitle: ["Nguyễn Thạc Bảo Ngọc, Inso", "Sơn Tùng M-TP", "NDMT, (S)TRONG", "Vy Oanh", "Mochiii", "Timeless"][n % 6], thumb: nil)
        }
        let songs = (0..<8).map { item($0) }
        let mixes = (0..<6).map { item($0, "playlist") }
        return Feed(updatedAt: Date().timeIntervalSince1970, lists: [
            FeedKey.mixes: FeedList(title: "Mixed for you", items: mixes),
            FeedKey.quickPicks: FeedList(title: "Quick picks", items: songs),
            FeedKey.trending: FeedList(title: "Trending", items: songs),
            FeedKey.newReleases: FeedList(title: "New releases", items: mixes),
            FeedKey.liked: FeedList(title: "Liked songs", items: songs),
            FeedKey.recent: FeedList(title: "Listen again", items: songs),
        ])
    }
}
