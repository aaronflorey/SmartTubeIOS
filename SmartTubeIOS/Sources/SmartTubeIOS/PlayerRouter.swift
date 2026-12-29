#if os(iOS)
import Foundation
import SmartTubeIOSCore

// MARK: - PlayerRouter
//
// Single "open this video" decision point for iOS.
//
// Every place in the app that lets the user tap a video (Home, Search, Browse,
// Channel, Playlist, Library, RSS, and the deep-link / Share-Extension handlers
// in RootView) calls `open(video:api:)` instead of reaching into
// `PlayerStateStore` or `TOSPlayerStateStore` directly. That keeps the
// TOS-vs-AVPlayer routing decision — and the mini-player conflict rule — in one
// place instead of duplicated across every view.
//
// Routing rules:
//   - Present the WKWebView-based TOS-compliant player, the default, unless the
//     user chose the native player (incognito playback ignores that choice), this
//     video fell back after an embed error (TOSPlayerStateStore.fallbackVideoId),
//     or a UI test turned `settingsStore.useTOSPlayerOnIOS` off.
//   - Otherwise present the AVPlayer-based pipeline.
// In both cases, any active mini-player for the *other* pipeline is stopped
// first — AVPlayer and TOS playback are mutually exclusive.
@MainActor
@Observable
public final class PlayerRouter {
    private let playerState: PlayerStateStore
    private let tosState: TOSPlayerStateStore
    private let settingsStore: SettingsStore

    public init(playerState: PlayerStateStore, tosState: TOSPlayerStateStore, settingsStore: SettingsStore) {
        self.playerState = playerState
        self.tosState = tosState
        self.settingsStore = settingsStore
    }

    /// Open `video` in whichever player pipeline is currently preferred.
    /// `incognito` (#94) skips recording this video to watch history / resume
    /// position — currently only honored by the TOS pipeline (the iOS default);
    /// the legacy AVPlayer pipeline's history recording isn't wired to it yet.
    public func open(video: Video, api: InnerTubeAPI, incognito: Bool = false) {
        let wantsNative = settingsStore.settings.useNativePlayerOnIOS && !incognito
        if settingsStore.useTOSPlayerOnIOS && !wantsNative && tosState.fallbackVideoId != video.id {
            if playerState.presentation != .hidden { playerState.stop() }
            tosState.play(video: video, api: api, incognito: incognito)
            return
        }
        if tosState.presentation != .hidden { tosState.stop() }
        playerState.play(video: video)
    }
}
#endif  // os(iOS)
