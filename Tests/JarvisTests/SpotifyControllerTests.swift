import XCTest
@testable import Jarvis

/// Only input-validation paths are exercised: each returns before any Web API request or
/// AppleScript runs, so these tests never touch the real Spotify app or account.
final class SpotifyControllerTests: XCTestCase {
    private func song(_ name: String, _ artist: String) -> SpotifyWebAPI.SearchItem {
        .init(id: name, uri: "spotify:track:\(name)", name: name, artist: artist, albumURI: nil, trackCount: nil)
    }
    private func artist(_ name: String) -> SpotifyWebAPI.SearchItem {
        .init(id: name, uri: "spotify:artist:\(name)", name: name, artist: "", albumURI: nil, trackCount: nil)
    }

    func testTopResultIsTheBestMatchUnlessItMissesWhatWasSaid() {
        let lights = song("Blinding Lights", "The Weeknd"), espresso = song("Espresso", "Sabrina Carpenter")
        let pick = SpotifyWebAPI.pickTop
        XCTAssertEqual(pick("blinding lights", lights, [lights], [artist("The Weeknd")]), lights)
        XCTAssertEqual(pick("blinding lights", espresso, [espresso, lights], [artist("The Weeknd")]), lights)
        XCTAssertEqual(pick("blinding lights the weeknd", nil, [espresso, lights], []), lights)
        // A song that shares its name with some artist, and an artist with a song of their name.
        XCTAssertEqual(pick("espresso", espresso, [espresso], [artist("Espresso")]), espresso)
        XCTAssertEqual(pick("tarkan", artist("Tarkan"), [song("Tarkan", "X")], [artist("Tarkan")]), artist("Tarkan"))
        XCTAssertEqual(pick("tarkan", nil, [song("Tarkan", "X")], [artist("Tarkan")]), artist("Tarkan"))
        let cambaz = song("Cambaz", "mor ve ötesi")
        XCTAssertEqual(pick("mor ve ötesi", cambaz, [cambaz], [artist("mor ve ötesi")]), artist("mor ve ötesi"))
        // Misheard: nothing has the words, so Spotify's fuzzy pick stands.
        XCTAssertEqual(pick("blayndin layts", lights, [espresso, lights], []), lights)
        XCTAssertEqual(pick("ısırgan", nil, [espresso, song("Isirgan", "Y")], []), song("Isirgan", "Y"))
        XCTAssertNil(pick("x", nil, [], []))
    }

    func testBestMatchIsReadFromTheSearchResponse() throws {
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data("""
        {"best_match":{"items":[{"type":"artist","id":"1","uri":"spotify:artist:1","name":"Tarkan"}]},
         "tracks":{"items":[null,{"id":"2","uri":"spotify:track:2","name":"Kuzu Kuzu","artists":[{"name":"Tarkan"}]}]}}
        """.utf8)) as? [String: Any])
        XCTAssertEqual(SpotifyWebAPI.bestMatch(in: json)?.isArtist, true)
        XCTAssertEqual(SpotifyWebAPI.searchItems(in: json, type: .track).map(\.name), ["Kuzu Kuzu"])
        XCTAssertNil(SpotifyWebAPI.bestMatch(in: [:]))
    }

    /// Opt-in: real catalog searches with the app-only token. Plays nothing, never uses the account.
    func testLiveSearchPicks() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["JARVIS_LIVE_SPOTIFY_TEST"] == "1", "Live search is opt-in")
        let cases: [(query: String, expected: String)] = [
            ("blinding lights", "The Weeknd — Blinding Lights"), ("espresso", "Sabrina Carpenter — Espresso"),
            ("blinding lights the weeknd", "The Weeknd — Blinding Lights"), ("the weeknd", "artist The Weeknd"),
            ("tarkan", "artist Tarkan"), ("barış manço", "artist Barış Manço"), ("duman", "artist Duman"),
            ("mor ve ötesi", "artist mor ve ötesi"), ("bir derdim var", "mor ve ötesi — Bir Derdim Var"),
            ("coldplay yellow", "Coldplay — Yellow"), ("bohemian rhapsody", "Queen — Bohemian Rhapsody"),
            ("şımarık", "Tarkan — Şımarık"), ("gülpembe", "Barış Manço — Gülpembe"),
            ("believer", "Imagine Dragons — Believer"), ("shape of you", "Ed Sheeran — Shape of You"),
            ("metallica", "artist Metallica"), ("islak islak", "Barış Akarsu — Islak Islak"),
            ("smells like teen spirit", "Nirvana — Smells Like Teen Spirit"),
        ]
        for (query, expected) in cases {
            let item = try await SpotifyWebAPI.shared.searchTopWithoutAccount(query: query, types: [.track, .artist])
            let got = item.uri.hasPrefix("spotify:artist:") ? "artist \(item.name)" : "\(item.artist) — \(item.name)"
            print("LIVE \(got.lowercased().hasPrefix(expected.lowercased()) ? "OK  " : "DIFF") '\(query)' → \(got)")
        }
    }

    func testMoodPlaylistPickSkipsRecentAndKeepsExactName() {
        let lists = (1...4).map { SpotifyWebAPI.TrackResult(uri: "spotify:playlist:p\($0)", name: "Sakin \($0)", artist: "") }
        for _ in 0..<50 {
            let pick = SpotifyController.pickPlaylist(lists, title: "sakin", recent: ["spotify:playlist:p1", "spotify:playlist:p2", "spotify:playlist:p3"])
            XCTAssertEqual(pick?.uri, "spotify:playlist:p4")
        }
        let allRecent = SpotifyController.pickPlaylist(lists, title: "sakin", recent: lists.map(\.uri))
        XCTAssertNotNil(allRecent)
        let picks = Set((0..<50).compactMap { _ in SpotifyController.pickPlaylist(lists, title: "sakin", recent: [])?.uri })
        XCTAssertGreaterThan(picks.count, 1)
        let exact = SpotifyController.pickPlaylist(lists, title: "Sakin 3", recent: ["spotify:playlist:p3"])
        XCTAssertEqual(exact?.uri, "spotify:playlist:p3")
        XCTAssertNil(SpotifyController.pickPlaylist([], title: "sakin", recent: []))
    }

    func testLikedSongOnlyReplacesAnotherVersionOfTheTopResult() {
        let versions = SpotifyWebAPI.versionsOfTopSong
        XCTAssertEqual(versions(["Blinding Lights", "Espresso", "Save Your Tears"]), [0])
        XCTAssertEqual(versions(["Blinding Lights - Live", "Espresso", "Blinding Lights", "Blinding Lights (Remix)"]), [0, 2, 3])
        XCTAssertEqual(versions(["Blinding Lights", "Blinding Lights (Remix)", "blinding lights"]), [0, 2])
        XCTAssertEqual(versions(["(I Can't Get No) Satisfaction", "[Intro]", "Espresso"]), [0])
        XCTAssertEqual(versions(["???", "!!!"]), [0])
        XCTAssertEqual(versions([]), [])
    }

    func testRememberedPlaylistsKeepNewestFive() {
        var recent: [String] = []
        for i in 1...7 { recent = SpotifyController.rememberedPlaylists(adding: "p\(i)", to: recent) }
        XCTAssertEqual(recent, ["p7", "p6", "p5", "p4", "p3"])
        XCTAssertEqual(SpotifyController.rememberedPlaylists(adding: "p5", to: recent), ["p5", "p7", "p6", "p4", "p3"])
    }

    func testPauseReportsStateInsteadOfAnImmediateAck() {
        XCTAssertEqual(SpotifyController.pauseMessage("alreadyPaused"), "Müzik zaten duraklatılmış")
        XCTAssertEqual(SpotifyController.pauseMessage("paused"), "Müzik durduruldu")
        XCTAssertNil(SpotifyController.pauseMessage("failed"))
        XCTAssertNil(SpotifyController.pauseMessage(nil))
        XCTAssertTrue(SpotifyManager.speaksResult(afterCommand: "Şarkıyı durdur"))
    }

    func testTrackURIValidationRejectsAppleScriptInjection() {
        XCTAssertTrue(SpotifyController.isValidTrackURI("spotify:track:4uLU6hMCjMI75M1A2tKUQC"))

        let malicious = [
            "spotify:track:abc\" & (do shell script \"id\") & \"",
            "spotify:track:abc\ntell application \"Finder\"",
            "spotify:track:",
            "spotify:album:4uLU6hMCjMI75M1A2tKUQC",
            "spotify:track:abc def",
            "https://open.spotify.com/track/abc",
        ]
        for uri in malicious {
            XCTAssertFalse(SpotifyController.isValidTrackURI(uri), "Accepted unsafe URI: \(uri)")
        }
    }

    func testInvalidTrackURIIsRefusedBeforeAnySideEffect() async {
        let track = SpotifyWebAPI.TrackResult(uri: "spotify:track:x\" & quit & \"", name: "x", artist: "y")
        let result = await SpotifyController.shared.playTrack(track)
        XCTAssertFalse(result.succeeded)
    }

    func testContextURIValidation() {
        XCTAssertTrue(SpotifyController.isValidContextURI("spotify:artist:1Xyo4u8uXC1ZmMpatF05PJ"))
        XCTAssertTrue(SpotifyController.isValidContextURI("spotify:playlist:37i9dQZF1DX4sWSpwq3LiO"))
        XCTAssertFalse(SpotifyController.isValidContextURI("spotify:track:4uLU6hMCjMI75M1A2tKUQC"))
        XCTAssertFalse(SpotifyController.isValidContextURI("spotify:album:x\" & quit & \""))
    }

    func testOutOfRangeVolumeIsRefused() async {
        for volume in [-1, 101, 1000] {
            let result = await SpotifyController.shared.setVolume(volume)
            XCTAssertFalse(result.succeeded, "Accepted volume \(volume)")
        }
    }

    func testBlankSearchQueryIsRefused() async {
        let result = await SpotifyController.shared.searchAndPlay(.freeText("   "))
        XCTAssertFalse(result.succeeded)
    }

    // MARK: - Liked Songs

    private func state(_ track: String, context: String?, playing: Bool) -> SpotifyWebAPI.CurrentlyPlaying {
        SpotifyWebAPI.CurrentlyPlaying(
            track: .init(uri: "spotify:track:\(track)", name: track, artist: ""),
            album: nil, isPlaying: playing, contextURI: context
        )
    }

    func testLikedSongsPlayAsTheCollectionContext() {
        XCTAssertEqual(SpotifyWebAPI.likedSongsContextURI(userID: "316ulr"), "spotify:user:316ulr:collection")
    }

    func testLikedSongsCountOnlyOncePlaying() {
        let context = SpotifyWebAPI.likedSongsContextURI(userID: "u")
        // Spotify said 204 but stayed stopped: the reported bug.
        XCTAssertFalse(SpotifyController.likedSongsStarted(context: context, before: nil, after: state("a", context: nil, playing: false)))
        XCTAssertTrue(SpotifyController.likedSongsStarted(context: context, before: nil, after: state("a", context: context, playing: true)))
        // Smart Shuffle swaps the collection for a generated playlist.
        XCTAssertTrue(SpotifyController.likedSongsStarted(
            context: context, before: state("a", context: nil, playing: false),
            after: state("b", context: "spotify:playlist:37i9dQZF1F5p3rmiWPIYgZ", playing: true)))
    }

    func testMusicAlreadyPlayingIsNotMistakenForLikedSongs() {
        let context = SpotifyWebAPI.likedSongsContextURI(userID: "u")
        let album = state("a", context: "spotify:album:x", playing: true)
        XCTAssertFalse(SpotifyController.likedSongsStarted(context: context, before: album, after: album))
        XCTAssertTrue(SpotifyController.likedSongsStarted(context: context, before: album, after: state("b", context: context, playing: true)))
    }
}
