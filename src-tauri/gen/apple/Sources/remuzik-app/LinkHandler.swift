import CoreSpotlight
import Foundation
import ObjectiveC
import UIKit
import UniformTypeIdentifiers

/// Spotlight results and `remuzik://` links. tao's scene delegate forwards a link that arrives
/// while the app runs to its own event loop and ignores Spotlight taps, so `ReMuzikCarPlay.m`'s
/// scene router (which already sits on the app delegate) hands both to this class: from the
/// connection options at launch, and from wrappers on the scene delegate while the app runs.
///
/// Links: `remuzik://play?kind=song&id=VIDEOID&name=Title`. Spotlight items carry their feed item
/// as `remuzik:<kind>:<id>`.
@objc(ReMuzikLinkHandler)
final class LinkHandler: NSObject {
    @objc static func receiveURL(_ url: URL) { handle(url: url) }
    @objc static func receiveActivity(_ activity: NSUserActivity) { handle(activity: activity) }

    static func handle(url: URL) {
        guard url.scheme == "remuzik", url.host == "play",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        else { return }
        func value(_ n: String) -> String { items.first { $0.name == n }?.value ?? "" }
        let kind = value("kind"), id = value("id")
        guard !kind.isEmpty, !id.isEmpty else { return }
        WidgetCommandChannel.dispatchPlay(kind: kind, id: id, name: value("name"))
    }

    static func handle(activity: NSUserActivity) {
        spotlightLog("links: activity \(activity.activityType)")
        guard activity.activityType == CSSearchableItemActionType,
              let identifier = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String
        else { return }
        // remuzik:<kind>:<id> — the id may itself contain colons, the kind never does.
        let parts = identifier.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "remuzik" else { return }
        let name = activity.userInfo?["kCSSearchableItemActivityTitle"] as? String ?? ""
        WidgetCommandChannel.dispatchPlay(kind: String(parts[1]), id: String(parts[2]), name: name)
    }
}

/// Puts the feed's songs, mixes and albums into Spotlight, so typing a title finds it and a tap plays it.
enum SpotlightIndexer {
    private static let domain = "com.remuzik.feed"

    static func reindex() {
        guard let feed = FeedStore.load() else { return }
        var seen = Set<String>()
        var items: [CSSearchableItem] = []
        for list in feed.lists.values {
            for item in list.items where seen.insert("\(item.kind):\(item.id)").inserted {
                let attributes = CSSearchableItemAttributeSet(contentType: .audio)
                attributes.title = item.title
                attributes.displayName = item.title
                attributes.keywords = [item.title, item.subtitle, "ReMuzik"]
                attributes.contentDescription = item.subtitle
                attributes.artist = item.kind == "song" ? item.subtitle : nil
                if let image = FeedStore.image(named: item.thumb) {
                    attributes.thumbnailData = image.jpegData(compressionQuality: 0.7)
                }
                items.append(CSSearchableItem(
                    uniqueIdentifier: "remuzik:\(item.kind):\(item.id)",
                    domainIdentifier: domain, attributeSet: attributes))
            }
        }
        let index = CSSearchableIndex.default()
        index.deleteSearchableItems(withDomainIdentifiers: [domain]) { _ in
            index.indexSearchableItems(items) { error in
                spotlightLog("spotlight: indexed \(items.count) items, error=\(String(describing: error))")
            }
        }
    }
}

@_silgen_name("remuzik_log")
private func remuzikLogC(_ message: UnsafePointer<CChar>)

/// Into the app's own log file, which can be pulled off a phone.
func spotlightLog(_ message: String) {
    message.withCString { remuzikLogC($0) }
}
