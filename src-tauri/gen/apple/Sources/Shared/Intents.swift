import AppIntents

/// Widget buttons. `AudioPlaybackIntent` tells the system these control audio playback, so it may
/// run them inside the app process (waking a suspended app) rather than in the widget extension;
/// the type is compiled into both targets for that. In the extension, the command falls back to a
/// Darwin notification plus a pending-command note (`WidgetCommandChannel`).
@available(iOS 17.0, *)
struct TogglePlayIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Play or Pause"
    static var openAppWhenRun = false

    func perform() async throws -> some IntentResult {
        WidgetCommandChannel.dispatch(.toggle)
        return .result()
    }
}

@available(iOS 17.0, *)
struct NextTrackIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Next Track"
    static var openAppWhenRun = false

    func perform() async throws -> some IntentResult {
        WidgetCommandChannel.dispatch(.next)
        return .result()
    }
}

@available(iOS 17.0, *)
struct PreviousTrackIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Previous Track"
    static var openAppWhenRun = false

    func perform() async throws -> some IntentResult {
        WidgetCommandChannel.dispatch(.prev)
        return .result()
    }
}

@available(iOS 17.0, *)
struct ToggleShuffleIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Shuffle"
    static var openAppWhenRun = false

    func perform() async throws -> some IntentResult {
        WidgetCommandChannel.dispatch(.shuffle)
        return .result()
    }
}

@available(iOS 17.0, *)
struct CycleRepeatIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Repeat"
    static var openAppWhenRun = false

    func perform() async throws -> some IntentResult {
        WidgetCommandChannel.dispatch(.repeatMode)
        return .result()
    }
}

@available(iOS 17.0, *)
struct SeekBackIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Back 15 Seconds"
    static var openAppWhenRun = false

    func perform() async throws -> some IntentResult {
        WidgetCommandChannel.dispatch(.seekBack)
        return .result()
    }
}

@available(iOS 17.0, *)
struct SeekForwardIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Forward 15 Seconds"
    static var openAppWhenRun = false

    func perform() async throws -> some IntentResult {
        WidgetCommandChannel.dispatch(.seekForward)
        return .result()
    }
}

/// A card or row of the feed widgets. It opens the app (a cold start cannot be trusted to bring the
/// player up in the background) and plays the item: a song, or the radio behind a mix or album.
@available(iOS 17.0, *)
struct PlayItemIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Play"
    static var openAppWhenRun = true

    @Parameter(title: "Kind") var kind: String
    @Parameter(title: "ID") var id: String
    @Parameter(title: "Name") var name: String

    init() {}
    init(kind: String, id: String, name: String) {
        self.kind = kind
        self.id = id
        self.name = name
    }

    func perform() async throws -> some IntentResult {
        WidgetCommandChannel.dispatchPlay(kind: kind, id: id, name: name)
        return .result()
    }
}

/// The Control Center toggle: sets playback to a given state rather than flipping it, so a stale
/// control can never invert what the user asked for.
@available(iOS 18.0, *)
struct SetPlayingIntent: SetValueIntent, AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Play or Pause"
    static var openAppWhenRun = false

    @Parameter(title: "Playing") var value: Bool

    init() {}

    func perform() async throws -> some IntentResult {
        WidgetCommandChannel.dispatch(value ? .play : .pause)
        return .result()
    }
}

/// "Play my liked songs" for Siri and Shortcuts.
@available(iOS 17.0, *)
struct PlayLikedSongsIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Play Liked Songs"
    static var openAppWhenRun = true

    func perform() async throws -> some IntentResult {
        WidgetCommandChannel.dispatchPlay(kind: "playlist", id: "VLLM", name: "Liked songs")
        return .result()
    }
}

/// "Play my mix": the first mix of the widget feed.
@available(iOS 17.0, *)
struct PlayMyMixIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Play My Mix"
    static var openAppWhenRun = true

    func perform() async throws -> some IntentResult {
        if let mix = FeedStore.load()?.lists[FeedKey.mixes]?.items.first {
            WidgetCommandChannel.dispatchPlay(kind: mix.kind, id: mix.id, name: mix.title)
        } else {
            WidgetCommandChannel.dispatchPlay(kind: "playlist", id: "VLLM", name: "Liked songs")
        }
        return .result()
    }
}
