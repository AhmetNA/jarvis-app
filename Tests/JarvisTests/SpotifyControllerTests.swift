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
        let waves = song("Heat Waves", "Glass Animals")
        XCTAssertEqual(pick("heat wave", waves, [waves], [artist("Heat Wave")]), waves)
        // Misheard: nothing has the words, so Spotify's fuzzy pick stands.
        XCTAssertEqual(pick("blayndin layts", lights, [espresso, lights], []), lights)
        XCTAssertEqual(pick("ısırgan", nil, [espresso, song("Isirgan", "Y")], []), song("Isirgan", "Y"))
        XCTAssertNil(pick("x", nil, [], []))
    }

    func testOnlyAMisheardTitleIsSearchedAgain() {
        let misheard = SpotifyWebAPI.isMisheardTitle
        XCTAssertTrue(misheard("blinding layts", song("Blinding Lights", "Some Cover Band")))
        XCTAssertFalse(misheard("blinding lights", song("Blinding Lights", "The Weeknd")))
        XCTAssertFalse(misheard("linkin park nam", song("Numb", "Linkin Park")))
        XCTAssertFalse(misheard("vikınd", artist("The Weeknd")))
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

    /// Opt-in: what a sentence ends up playing, through the installed parser model and Spotify's
    /// real search (app-only token). Plays nothing and never uses the account.
    /// "sentence|artist|title", without a title when the artist itself is asked for.
    func testLiveSentencesFindTheSong() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["JARVIS_LIVE_SPOTIFY_TEST"] == "1", "Live search is opt-in")
        let clean = """
        blinding lights aç|The Weeknd|Blinding Lights
        blinding lights spotify da aç|The Weeknd|Blinding Lights
        Spotify'da The Weeknd Blinding Lights çal|The Weeknd|Blinding Lights
        espresso aç|Sabrina Carpenter|Espresso
        Sabrina Carpenter'dan Espresso çal|Sabrina Carpenter|Espresso
        starboy çalar mısın|The Weeknd|Starboy
        bir derdim var aç|mor ve ötesi|Bir Derdim Var
        Mor ve Ötesi Cambaz çal|mor ve ötesi|Cambaz
        Duman Senden Daha Güzel aç|Duman|Senden Daha Güzel
        Tarkan'ın Kuzu Kuzu şarkısını aç|Tarkan|Kuzu Kuzu
        Sezen Aksu Gülümse çal|Sezen Aksu|Gülümse
        Barış Manço Dağlar Dağlar aç|Barış Manço|Dağlar Dağlar
        Şebnem Ferah Sil Baştan çal|Şebnem Ferah|Sil Baştan
        Teoman Paramparça aç|Teoman|Paramparça
        Manga Dünyanın Sonuna Doğmuşum çal|maNga|Dünyanın Sonuna Doğmuşum
        Sertab Erener aç|Sertab Erener|
        Müslüm Gürses Affet aç|Müslüm Gürses|Affet
        Athena Senden Benden Bizden çal|Athena|Senden Benden Bizden
        Bad Guy aç|Billie Eilish|bad guy
        Billie Eilish aç|Billie Eilish|
        Someone Like You çal|Adele|Someone Like You
        Adele'den bir şarkı çal|Adele|
        Radiohead Creep aç|Radiohead|Creep
        creep aç|Radiohead|Creep
        Arctic Monkeys Do I Wanna Know çal|Arctic Monkeys|Do I Wanna Know
        Linkin Park Numb aç|Linkin Park|Numb
        In the End çal Linkin Park|Linkin Park|In the End
        Eminem Lose Yourself aç|Eminem|Lose Yourself
        Daft Punk Get Lucky aç|Daft Punk|Get Lucky
        Dua Lipa Levitating çal|Dua Lipa|Levitating
        Harry Styles As It Was aç|Harry Styles|As It Was
        Motive aç Spotify'da|Motive|
        Ezhel Geceler çal|Ezhel|Geceler
        Yüzyüzeyken Konuşuruz Dinle Beni Bi aç|Yüzyüzeyken Konuşuruz|Dinle Beni Bi
        Dolu Kadehi Ters Tut aç|Dolu Kadehi Ters Tut|
        Madrigal Seni Dert Etmeler çal|Madrigal|Seni Dert Etmeler
        blinding lights aç spotify|The Weeknd|Blinding Lights
        payphone aç|Maroon 5|Payphone
        all of me aç|John Legend|All of Me
        heat wave şarkısını aç|Glass Animals|Heat Waves
        """
        let misheard = """
        blayndin layts aç|The Weeknd|Blinding Lights
        blinding layts çal|The Weeknd|Blinding Lights
        vikınd blinding lights aç|The Weeknd|Blinding Lights
        the weekend starboy çal|The Weeknd|Starboy
        şeyp of yu çal|Ed Sheeran|Shape of You
        bilivır aç|Imagine Dragons|Believer
        imacın dragons believer aç|Imagine Dragons|Believer
        koldpley yellow aç|Coldplay|Yellow
        bohemyan rapsodi çal|Queen|Bohemian Rhapsody
        bili ayliş bad guy aç|Billie Eilish|bad guy
        edel hello çal|Adele|Hello
        linkin park nam aç|Linkin Park|Numb
        metalika nothing else matters aç|Metallica|Nothing Else Matters
        sımels layk tin spirit aç|Nirvana|Smells Like Teen Spirit
        """
        let cleanRate = await liveRate("CLEAN", clean)
        _ = await liveRate("MISHEARD", misheard)
        XCTAssertGreaterThanOrEqual(cleanRate, 0.95)
    }

    private func liveRate(_ group: String, _ cases: String) async -> Double {
        func folded(_ text: String) -> String {
            SpotifyRequestParser.foldedWords(text).joined(separator: " ").replacingOccurrences(of: "ı", with: "i")
        }
        let rows = cases.split(separator: "\n").map { $0.components(separatedBy: "|") }
        var right = 0
        for row in rows {
            let parse = await SpotifyRequestParser.queryOllama(transcript: row[0], model: SpotifyRequestParser.parserModel, timeout: 15)
            var got = "not a search"
            if case .search(let request)? = SpotifyManager.decide(rules: nil, parse: parse, text: row[0], commandMode: true) {
                let item = await liveItem(request)
                let isArtist = item?.uri.hasPrefix("spotify:artist:") == true
                got = "\(request.kind) → " + (item.map { isArtist ? $0.name : "\($0.artist) — \($0.name)" } ?? "nothing")
                let ok = row[2].isEmpty
                    ? isArtist && folded(item?.name ?? "") == folded(row[1])
                    : !isArtist && folded(item?.artist ?? "") == folded(row[1]) && folded(item?.name ?? "").hasPrefix(folded(row[2]))
                if ok { right += 1; continue }
            }
            print("LIVE \(group) wrong: '\(row[0])' → \(got)")
        }
        print("LIVE \(group) \(right)/\(rows.count)")
        return Double(right) / Double(rows.count)
    }

    /// The lookups of `SpotifyController.searchAndPlay`, without the account or playback.
    private func liveItem(_ request: SpotifySearchRequest) async -> SpotifyWebAPI.TrackResult? {
        func top(_ types: [SpotifyWebAPI.SearchType]) async -> SpotifyWebAPI.TrackResult? {
            for query in request.searchQueries {
                if let item = try? await SpotifyWebAPI.shared.searchTopWithoutAccount(query: query, types: types) { return item }
            }
            return nil
        }
        if request.kind == .artist {
            let found = await top([.artist])
            if let found, SpotifyWebAPI.sameName(found.name, request.artist) { return found }
            return await top([.track, .artist]) ?? found
        }
        return await top(request.artist.isEmpty ? [.track, .artist] : [.track])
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
