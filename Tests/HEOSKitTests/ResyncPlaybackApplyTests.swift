import Testing
import NeosDomain
@testable import HEOSKit

@Suite("Resync Playback Apply")
@MainActor
struct ResyncPlaybackApplyTests {

    @Test func appliesBothWhenPresent() async {
        let updater = MockStateUpdater()
        updater.selectedPlayerID = 42
        await applyResyncedPlayback(pid: 42, playState: .play, nowPlaying: (NowPlayingMedia(), []), to: updater)
        #expect(updater.playState == .play)
        #expect(updater.calls.contains { $0.hasPrefix("setNowPlaying") })
    }

    // The clobber guard: a failed fetch (nil) must leave existing state untouched.
    @Test func skipsEverythingWhenAllNil() async {
        let updater = MockStateUpdater()
        updater.selectedPlayerID = 42
        await applyResyncedPlayback(pid: 42, playState: nil, nowPlaying: nil, to: updater)
        #expect(updater.playState == nil)
        #expect(!updater.calls.contains { $0.hasPrefix("setPlayState") })
        #expect(!updater.calls.contains { $0.hasPrefix("setNowPlaying") })
    }

    @Test func appliesPlayStateButSkipsNowPlayingWhenNil() async {
        let updater = MockStateUpdater()
        updater.selectedPlayerID = 42
        await applyResyncedPlayback(pid: 42, playState: .pause, nowPlaying: nil, to: updater)
        #expect(updater.playState == .pause)
        #expect(!updater.calls.contains { $0.hasPrefix("setNowPlaying") })
    }

    @Test func skipsASpeakerNoLongerSelected() async {
        let updater = MockStateUpdater()
        updater.selectedPlayerID = 7
        await applyResyncedPlayback(pid: 42, playState: .play, nowPlaying: (NowPlayingMedia(), []), to: updater)
        #expect(updater.calls.isEmpty)
    }
}
