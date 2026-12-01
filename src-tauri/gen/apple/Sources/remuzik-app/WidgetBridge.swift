import Foundation
import UIKit
import WidgetKit

/// The app side of the widget bridge: Rust (`media.rs`) hands every Now Playing push to
/// `remuzik_widget_publish`, which mirrors it into the App Group for the widget extension. Widget
/// buttons come back over `WidgetCommandChannel` (`remuzik_widget_set_command_handler`).

/// Rust's callback, invoked with a `RemoteCommand.code`. A C-convention pointer: no captures, so
/// the observer below reads it from this global.
private var rustCommandHandler: (@convention(c) (Int32) -> Void)?

/// Last snapshot mirrored to the widget, so reloads happen on a real change only — WidgetKit's
/// reload budget does not survive a reload per position tick.
private var lastTrackKey = ""
private var lastPlaying = false
private var lastSnapshot: NowPlayingSnapshot?
/// Shuffle / repeat as last reported by the app; stamped into every snapshot written.
private var currentShuffle = false
private var currentRepeat = 0

@_cdecl("remuzik_widget_set_command_handler")
func remuzikWidgetSetCommandHandler(_ handler: @escaping @convention(c) (Int32) -> Void) {
    rustCommandHandler = handler
    WidgetCommandChannel.inProcessHandler = { command in rustCommandHandler?(command.code) }
    let center = CFNotificationCenterGetDarwinNotifyCenter()
    for command in RemoteCommand.allCases {
        CFNotificationCenterAddObserver(
            center, nil,
            { _, _, name, _, _ in
                guard let command = WidgetCommandChannel.command(forName: name) else { return }
                rustCommandHandler?(command.code)
            },
            WidgetCommandChannel.darwinName(command).rawValue,
            nil,
            .deliverImmediately
        )
    }
    // A button tapped while the app was not running: honour it now if it is still fresh.
    if let pending = WidgetCommandChannel.takePending() {
        handler(pending.code)
    }
}

@_cdecl("remuzik_widget_publish")
func remuzikWidgetPublish(_ json: UnsafePointer<CChar>, _ art: UnsafePointer<UInt8>?, _ artLen: Int) {
    guard let data = String(cString: json).data(using: .utf8),
          let incoming = try? JSONDecoder().decode(NowPlayingSnapshot.self, from: data)
    else { return }
    let artworkChanged = art != nil && artLen > 0
    if let art, artworkChanged {
        WidgetStore.saveArtwork(Data(bytes: art, count: artLen))
    }

    // Reload the widgets when something a timeline cannot work out by itself changed: the track,
    // play/pause, or a seek (the position no longer matches where the clock says it should be).
    let trackKey = "\(incoming.title)|\(incoming.artist)"
    var seeked = false
    if let previous = lastSnapshot, trackKey == lastTrackKey, incoming.playing == lastPlaying {
        seeked = abs(previous.positionAt(Date()) - incoming.position) > 2.5
    }
    var snapshot = incoming
    snapshot.shuffle = currentShuffle
    snapshot.repeatMode = currentRepeat
    WidgetStore.save(snapshot)
    if trackKey != lastTrackKey || snapshot.playing != lastPlaying || seeked || artworkChanged {
        lastTrackKey = trackKey
        lastPlaying = snapshot.playing
        reloadNowPlayingWidgets()
    }
    lastSnapshot = snapshot
}

@_cdecl("remuzik_widget_publish_modes")
func remuzikWidgetPublishModes(_ shuffle: Bool, _ repeatMode: Int32) {
    guard shuffle != currentShuffle || Int(repeatMode) != currentRepeat else { return }
    currentShuffle = shuffle
    currentRepeat = Int(repeatMode)
    guard var snapshot = WidgetStore.load() else { return }
    snapshot.shuffle = shuffle
    snapshot.repeatMode = Int(repeatMode)
    WidgetStore.save(snapshot)
    lastSnapshot = snapshot
    reloadNowPlayingWidgets()
}

/// Only the playback widgets follow playback; the feed widgets reload when the feed is rewritten,
/// so a play/pause does not spend their reload budget.
private func reloadNowPlayingWidgets() {
    WidgetCenter.shared.reloadTimelines(ofKind: "ReMuzikNowPlaying")
    WidgetCenter.shared.reloadTimelines(ofKind: "ReMuzikLockScreen")
    if #available(iOS 18.0, *) {
        ControlCenter.shared.reloadControls(ofKind: "ReMuzikPlayPauseControl")
    }
}

// MARK: - Feed widgets

/// The App Group container's path for Rust to write the feed into. Leaked deliberately: it is
/// asked for once and kept for the life of the process.
@_cdecl("remuzik_widget_container_path")
func remuzikWidgetContainerPath() -> UnsafePointer<CChar>? {
    guard let path = WidgetStore.container?.path else { return nil }
    return UnsafePointer(strdup(path))
}

@_cdecl("remuzik_widget_feed_updated")
func remuzikWidgetFeedUpdated() {
    WidgetCenter.shared.reloadTimelines(ofKind: "ReMuzikMixes")
    WidgetCenter.shared.reloadTimelines(ofKind: "ReMuzikSongList")
    DispatchQueue.global(qos: .utility).async { SpotlightIndexer.reindex() }
}

/// 0 light, 1 medium, 2 selection, 3 success.
@_cdecl("remuzik_haptic")
func remuzikHaptic(_ kind: Int32) {
    DispatchQueue.main.async {
        switch kind {
        case 0: UIImpactFeedbackGenerator(style: .light).impactOccurred()
        case 1: UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        case 2: UISelectionFeedbackGenerator().selectionChanged()
        default: UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
    }
}

private var rustPlayHandler: (@convention(c) (UnsafePointer<CChar>?, UnsafePointer<CChar>?, UnsafePointer<CChar>?) -> Void)?

private func deliverPendingPlay() {
    guard let item = WidgetCommandChannel.takePendingPlay() else { return }
    item.kind.withCString { k in
        item.id.withCString { i in
            item.name.withCString { n in rustPlayHandler?(k, i, n) }
        }
    }
}

@_cdecl("remuzik_widget_set_play_handler")
func remuzikWidgetSetPlayHandler(
    _ handler: @escaping @convention(c) (UnsafePointer<CChar>?, UnsafePointer<CChar>?, UnsafePointer<CChar>?) -> Void
) {
    rustPlayHandler = handler
    WidgetCommandChannel.inProcessPlayHandler = { kind, id, name in
        kind.withCString { k in id.withCString { i in name.withCString { n in handler(k, i, n) } } }
    }
    CFNotificationCenterAddObserver(
        CFNotificationCenterGetDarwinNotifyCenter(), nil,
        { _, _, _, _, _ in deliverPendingPlay() },
        WidgetCommandChannel.playNotification as CFString, nil, .deliverImmediately)
    // The tap that launched the app left its item before the app was up to hear about it.
    deliverPendingPlay()
}
