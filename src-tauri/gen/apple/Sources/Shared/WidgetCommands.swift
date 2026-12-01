import CoreFoundation
import Foundation

/// A transport/control command a widget sends back to the app. Darwin notifications carry no
/// payload, so each command is its own notification name; the numeric code is what the Rust side
/// receives (`media.rs::widget_command`).
enum RemoteCommand: String, CaseIterable {
    case toggle, play, pause, next, prev, shuffle, repeatMode, seekBack, seekForward

    var code: Int32 {
        switch self {
        case .toggle: return 0
        case .play: return 1
        case .pause: return 2
        case .next: return 3
        case .prev: return 4
        case .shuffle: return 5
        case .repeatMode: return 6
        case .seekBack: return 7
        case .seekForward: return 8
        }
    }
}

enum WidgetCommandChannel {
    private static let prefix = "com.remuzik.app.cmd."

    static func darwinName(_ command: RemoteCommand) -> CFNotificationName {
        CFNotificationName((prefix + command.rawValue) as CFString)
    }

    static func command(forName name: CFNotificationName?) -> RemoteCommand? {
        guard let raw = name?.rawValue as String?, raw.hasPrefix(prefix) else { return nil }
        return RemoteCommand(rawValue: String(raw.dropFirst(prefix.count)))
    }

    /// Set by the app: when an intent runs inside the app process (`AudioPlaybackIntent` does when
    /// the system can), the command goes straight to the player instead of through a notification.
    nonisolated(unsafe) static var inProcessHandler: ((RemoteCommand) -> Void)?

    /// What every widget button calls: show the new state at once, then deliver.
    static func dispatch(_ command: RemoteCommand) {
        WidgetStore.applyOptimistic(command)
        if let handler = inProcessHandler {
            handler(command)
        } else {
            send(command)
        }
    }

    /// Widget side: nudge the running app, and leave a note for the next launch in case it isn't.
    static func send(_ command: RemoteCommand) {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(), darwinName(command), nil, nil, true)
        struct Pending: Codable { var cmd: String; var at: Double }
        guard let url = WidgetStore.container?.appendingPathComponent(WidgetStore.pendingCommandName),
              let data = try? JSONEncoder().encode(
                  Pending(cmd: command.rawValue, at: Date().timeIntervalSince1970))
        else { return }
        try? data.write(to: url, options: .atomic)
    }

    /// Set by the app: starts playing a card or row (`kind`, `id`, `name`).
    nonisolated(unsafe) static var inProcessPlayHandler: ((String, String, String) -> Void)?

    static let playNotification = "com.remuzik.app.play"

    /// A tapped card or row. Darwin notifications carry no payload, so when the app is not the
    /// process running the intent, the item goes into a file the app reads when the notification
    /// (or its next launch) arrives.
    static func dispatchPlay(kind: String, id: String, name: String) {
        if let handler = inProcessPlayHandler {
            handler(kind, id, name)
            return
        }
        struct Pending: Codable { var kind: String; var id: String; var name: String; var at: Double }
        if let url = WidgetStore.container?.appendingPathComponent("pending_play.json"),
           let data = try? JSONEncoder().encode(
               Pending(kind: kind, id: id, name: name, at: Date().timeIntervalSince1970)) {
            try? data.write(to: url, options: .atomic)
        }
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(playNotification as CFString), nil, nil, true)
    }

    /// App side: the item a widget left, if it is still fresh. Read on every play notification and
    /// at startup, because a launch the tap caused misses the notification.
    static func takePendingPlay() -> (kind: String, id: String, name: String)? {
        struct Pending: Codable { var kind: String; var id: String; var name: String; var at: Double }
        guard let url = WidgetStore.container?.appendingPathComponent("pending_play.json"),
              let data = try? Data(contentsOf: url),
              let p = try? JSONDecoder().decode(Pending.self, from: data)
        else { return nil }
        try? FileManager.default.removeItem(at: url)
        guard Date().timeIntervalSince1970 - p.at < 120 else { return nil }
        return (p.kind, p.id, p.name)
    }

    /// App side, at startup: a command posted while the app was not running, if it is still fresh.
    static func takePending() -> RemoteCommand? {
        struct Pending: Codable { var cmd: String; var at: Double }
        guard let url = WidgetStore.container?.appendingPathComponent(WidgetStore.pendingCommandName),
              let data = try? Data(contentsOf: url),
              let pending = try? JSONDecoder().decode(Pending.self, from: data)
        else { return nil }
        try? FileManager.default.removeItem(at: url)
        guard Date().timeIntervalSince1970 - pending.at < 120 else { return nil }
        return RemoteCommand(rawValue: pending.cmd)
    }
}
