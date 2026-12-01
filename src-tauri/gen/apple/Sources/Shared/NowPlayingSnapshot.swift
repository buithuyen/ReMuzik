import Foundation
import SwiftUI
import UIKit

/// What the main app publishes for the widget: one JSON file plus the cover
/// in the App Group container. Field names must match the serde_json object built in
/// `src-tauri/src/media.rs` (`publish_widget`).
struct NowPlayingSnapshot: Codable {
    var title: String
    var artist: String
    var album: String?
    var duration: Double
    var position: Double
    var playing: Bool
    /// Unix seconds when `position` was sampled; the widget advances it by wall clock while playing.
    var updatedAt: Double
    /// Queue modes the widgets can switch: shuffle on/off and repeat (0 off, 1 all, 2 one). Optional
    /// so an older snapshot file still decodes.
    var shuffle: Bool?
    var repeatMode: Int?

    /// Position at `date`, advanced by the wall clock while playing, clamped to the track.
    func positionAt(_ date: Date = Date()) -> Double {
        var p = position
        if playing { p += date.timeIntervalSince1970 - updatedAt }
        if duration > 0 { p = min(p, duration) }
        return max(p, 0)
    }

    /// A `ProgressView(timerInterval:)` range that counts on its own while playing.
    func progressInterval(at date: Date = Date()) -> ClosedRange<Date>? {
        guard duration > 0 else { return nil }
        let elapsed = positionAt(date)
        let start = date.addingTimeInterval(-elapsed)
        return start...start.addingTimeInterval(duration)
    }
}

enum WidgetStore {
    static let appGroup = "group.com.remuzik.app"
    static let snapshotName = "now_playing.json"
    static let artworkName = "now_playing_artwork.jpg"
    static let pendingCommandName = "pending_command.json"
    static let tintName = "now_playing_tint.json"

    static var container: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)
    }

    static var snapshotURL: URL? { container?.appendingPathComponent(snapshotName) }
    static var artworkURL: URL? { container?.appendingPathComponent(artworkName) }

    static func load() -> NowPlayingSnapshot? {
        guard let url = snapshotURL, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(NowPlayingSnapshot.self, from: data)
    }

    static func save(_ snapshot: NowPlayingSnapshot) {
        guard let url = snapshotURL, let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to: url, options: .atomic)
    }

    /// Stores the cover as a small JPEG: the widgets draw at most ~200 pt, and
    /// decoding the full-size original on every refresh is slow and can exceed their memory limit.
    static func saveArtwork(_ data: Data) {
        guard let url = artworkURL, let image = UIImage(data: data) else { return }
        let target: CGFloat = 400
        let scale = min(1, target / max(image.size.width, image.size.height))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let small = UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.82) {
            _ in image.draw(in: CGRect(origin: .zero, size: size))
        }
        try? small.write(to: url, options: .atomic)
        saveTint(from: image)
    }

    /// The cover's dominant colour, nudged to something that works as a dark backdrop: its hue,
    /// more saturated, at a fixed low brightness.
    private static func saveTint(from image: UIImage) {
        guard let url = container?.appendingPathComponent(tintName), let cg = image.cgImage else { return }
        var pixel = [UInt8](repeating: 0, count: 4)
        guard let ctx = CGContext(
            data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0
        UIColor(red: CGFloat(pixel[0]) / 255, green: CGFloat(pixel[1]) / 255,
                blue: CGFloat(pixel[2]) / 255, alpha: 1).getHue(&h, saturation: &s, brightness: &b, alpha: nil)
        let tint = UIColor(hue: h, saturation: min(1, s * 1.3 + 0.08), brightness: 0.5, alpha: 1)
        var r: CGFloat = 0, g: CGFloat = 0, bl: CGFloat = 0
        tint.getRed(&r, green: &g, blue: &bl, alpha: nil)
        try? JSONEncoder().encode([r, g, bl]).write(to: url, options: .atomic)
    }

    static func tint() -> Color? {
        guard let url = container?.appendingPathComponent(tintName),
              let data = try? Data(contentsOf: url),
              let c = try? JSONDecoder().decode([Double].self, from: data), c.count == 3
        else { return nil }
        return Color(red: c[0], green: c[1], blue: c[2])
    }

    /// Reflect a button press in the snapshot right away. WidgetKit redraws the widget as soon as
    /// the intent returns, which is before the app has pushed the real state.
    static func applyOptimistic(_ command: RemoteCommand) {
        guard var snapshot = load() else { return }
        let now = Date()
        switch command {
        case .toggle, .play, .pause:
            let position = snapshot.positionAt(now)
            switch command {
            case .toggle: snapshot.playing.toggle()
            case .play: snapshot.playing = true
            default: snapshot.playing = false
            }
            snapshot.position = position
            snapshot.updatedAt = now.timeIntervalSince1970
        case .shuffle:
            snapshot.shuffle = !(snapshot.shuffle ?? false)
        case .repeatMode:
            snapshot.repeatMode = ((snapshot.repeatMode ?? 0) + 1) % 3
        case .seekBack, .seekForward:
            let delta: Double = command == .seekBack ? -15 : 15
            let target = snapshot.positionAt(now) + delta
            snapshot.position = snapshot.duration > 0 ? min(max(target, 0), snapshot.duration) : max(target, 0)
            snapshot.updatedAt = now.timeIntervalSince1970
        default:
            return
        }
        save(snapshot)
    }

    static func artworkImage() -> UIImage? {
        guard let url = artworkURL, let data = try? Data(contentsOf: url) else { return nil }
        return UIImage(data: data)
    }
}
