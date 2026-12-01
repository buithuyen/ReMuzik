import AppIntents

/// What Siri, Spotlight and the Shortcuts app offer for ReMuzik without the user building anything.
/// Every phrase has to contain the app name. Only the app target hosts this provider.
@available(iOS 17.0, *)
struct ReMuzikShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: TogglePlayIntent(),
            phrases: [
                "Play or pause \(.applicationName)",
                "Pause \(.applicationName)",
                "Resume \(.applicationName)",
            ],
            shortTitle: "Play / Pause",
            systemImageName: "playpause.fill")
        AppShortcut(
            intent: NextTrackIntent(),
            phrases: ["Next song on \(.applicationName)", "Skip song on \(.applicationName)"],
            shortTitle: "Next Track",
            systemImageName: "forward.fill")
        AppShortcut(
            intent: PreviousTrackIntent(),
            phrases: ["Previous song on \(.applicationName)"],
            shortTitle: "Previous Track",
            systemImageName: "backward.fill")
        AppShortcut(
            intent: ToggleShuffleIntent(),
            phrases: ["Shuffle \(.applicationName)"],
            shortTitle: "Shuffle",
            systemImageName: "shuffle")
        AppShortcut(
            intent: PlayLikedSongsIntent(),
            phrases: ["Play my liked songs on \(.applicationName)", "Play liked songs in \(.applicationName)"],
            shortTitle: "Liked Songs",
            systemImageName: "heart.fill")
        AppShortcut(
            intent: PlayMyMixIntent(),
            phrases: ["Play my mix on \(.applicationName)", "Play a mix on \(.applicationName)"],
            shortTitle: "My Mix",
            systemImageName: "wand.and.stars")
    }
}
