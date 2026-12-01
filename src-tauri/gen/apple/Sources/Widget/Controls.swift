import AppIntents
import SwiftUI
import WidgetKit

/// Control Center / Lock Screen controls (iOS 18). They share the widgets' intents, so a press goes
/// through the same path as a widget button.

@available(iOS 18.0, *)
struct PlayStateProvider: ControlValueProvider {
    var previewValue: Bool { false }
    func currentValue() async throws -> Bool { WidgetStore.load()?.playing ?? false }
}

@available(iOS 18.0, *)
struct PlayPauseControl: ControlWidget {
    static let kind = "ReMuzikPlayPauseControl"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind, provider: PlayStateProvider()) { playing in
            ControlWidgetToggle("ReMuzik", isOn: playing, action: SetPlayingIntent()) { isOn in
                Label(isOn ? "Playing" : "Paused", systemImage: isOn ? "pause.fill" : "play.fill")
            }
        }
        .displayName("Play / Pause")
        .description("Play or pause ReMuzik.")
    }
}

@available(iOS 18.0, *)
struct NextTrackControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "ReMuzikNextControl") {
            ControlWidgetButton(action: NextTrackIntent()) {
                Label("Next", systemImage: "forward.fill")
            }
        }
        .displayName("Next Track")
        .description("Skip to the next track in ReMuzik.")
    }
}
