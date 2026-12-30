import AppKit
import AVFoundation
import SQLite3

@main
enum DesktopEvaluation {
    @MainActor
    static func main() async {
        let cases: [(String, [DesktopCommand]?)] = [
            ("Could you please turn the volume down?", [.volume(.down)]),
            ("Please, resume playback.", [.media(.resume, nil)]),
            ("Can you please type Hello and open Finder", [.type("Hello and open Finder")]),
            ("Open Calculator", [.open("Calculator")]),
            ("open my downloads", [.folder(.downloads)]),
            ("Open Kidrah Music", [.folder(.musicLibrary)]),
            ("open my draft", [.openDraft]),
            ("open TextEdit and type Buy milk and press enter", [.open("TextEdit"), .type("Buy milk and press enter")]),
            ("type the words open Chrome and click send", [.type("the words open Chrome and click send")]),
            ("scroll down a lot", [.scroll(.down, 2)]),
            ("go to the top", [.scroll(.top, 1)]),
            ("set volume to 23%", [.volume(.set(23))]),
            ("set volume to 101%", nil),
            ("close this tab", [.shortcut(.closeTab)]),
            ("close Chrome", [.close("Chrome")]),
            ("quit Chrome", [.quit("Chrome")]),
            ("play the second short", [.nth(2, "short")]),
            ("take a screenshot", [.screenshot]),
            ("play My Song", [.song(.init(title: "My Song", artist: nil, destination: .automatic))]),
            ("put on Nights by Frank Ocean", [.song(.init(title: "Nights", artist: "Frank Ocean", destination: .automatic))]),
            ("Play Nights by Frank Ocean on YouTube.", [.song(.init(title: "Nights", artist: "Frank Ocean", destination: .youtube))]),
            ("Play Nights from Kidrah Music", [.song(.init(title: "Nights", artist: nil, destination: .local))]),
            ("Play Nights on Apple Music", [.song(.init(title: "Nights", artist: nil, destination: .appleMusic))]),
            ("Play some music", [.media(.resume, nil)]),
            ("send it", [.networkAction]),
            ("open my chat with Ria", [.networkAction]),
            ("open Calculator and scroll down", [.open("Calculator"), .scroll(.down, 1)]),
            ("Don’t open Calculator", nil),
            ("How are you?", nil),
            ("fill this form", nil),
            ("open pictures", [.folder(.pictures)]),
            ("empty the trash", [.emptyTrash]),
            ("create a new document in TextEdit", [.newItem(inApp: "TextEdit", kind: "document")]),
            ("reopen closed tab", [.shortcut(.reopenTab)]),
            ("open my chat with Ria on WhatsApp", [.communication(.open(.whatsapp, recipient: "Ria"))]),
            ("send to Ria on Messages saying hello", [.communication(.send(.messages, recipient: "Ria", text: "hello"))]),
            ("send the draft to Ria on Messages", [.communication(.sendDraft(.messages, recipient: "Ria"))]),
            ("open my chat with Ria on WhatsApp and send \"Meet me at two\"", [.communication(.send(.whatsapp, recipient: "Ria", text: "Meet me at two"))]),
            ("mute me", [.communication(.discord(.mute(true), explicit: false))]),
            ("join General voice on Discord", [.communication(.discord(.join("General"), explicit: true))]),
            ("play Nights by Frank Ocean on Spotify", [.song(.init(title: "Nights", artist: "Frank Ocean", destination: .spotify))]),
            ("play Blonde album on Spotify", [.spotify(.init(title: "Blonde", artist: nil, kind: .album))]),
            ("search Spotify for Daniel Caesar", [.searchInApp("spotify", "Daniel Caesar")]),
            ("pause Spotify", [.namedMedia(.pause, "spotify")]),
            ("pause music", [.media(.pause, nil)]),
            ("unpause", [.media(.resume, nil)]),
            ("unpause the music", [.media(.resume, nil)]),
            ("unpause Spotify", [.namedMedia(.resume, "spotify")]),
            ("resume the video on YouTube", [.namedMedia(.resume, "youtube")]),
            ("pause YouTube Music", [.namedMedia(.pause, "youtube")]),
            ("unpause Kidrah Music", [.namedMedia(.resume, "kidrah music")]),
            ("next video on YouTube", [.namedMedia(.next, "youtube")]),
            ("close the YouTube tab", [.namedTab(URL(string: "https://www.youtube.com")!, close: true)]),
            ("open Notion page Study Guide", [.personal(.notion("Study Guide", database: false))]),
            ("switch to Arc space Design", [.personal(.arc("Design"))]),
            ("open YouTube channel Example Creator", [.youtube(.channel("Example Creator"))]),
            ("open the shorts tab", [.youtube(.section("shorts"))]),
            ("tell my Claude Code instance in Work to run tests", [.claude(.init(workspace: "Work", prompt: "run tests"))]),
            ("tell my Claude Code instance in Work to run tests\nand restart", [.networkAction]),

        ]
        for (phrase, result) in cases {
            precondition(DesktopCommand.plan(phrase) == result, "Unexpected plan for \(phrase): \(String(describing: DesktopCommand.plan(phrase)))")
        }
        let combined = DesktopCommand.plan("open YouTube and search for lofi")
        precondition(combined?.count == 2)
        if case .browser(let search) = combined?.last {
            precondition(search.url.host == "www.youtube.com")
            precondition(search.url.query()?.contains("search_query=lofi") == true)
        } else { preconditionFailure("The follow-up didn't stay on YouTube.") }

        precondition(DesktopCommand.modelSelection("press enter") == nil)
        precondition(DesktopCommand.modelSelection("open a URL") == nil)
        precondition(DesktopCommand.modelSelection("volume down") == .volume(.down))
        precondition(DesktopCommand.earlyOpening("open TextEdit and type") == "textedit")
        precondition(DesktopCommand.earlyOpening("open TextEdit") == nil)
        precondition(DesktopCommand.earlyOpening("open Chrome and go to") == nil)
        precondition(DesktopCommand.earlyOpening("open TextEdit and type, actually cancel") == nil)
        let start = ContinuousClock.now
        for _ in 0..<50 {
            for (phrase, _) in cases { _ = DesktopCommand.plan(phrase) }
        }
        let time = start.duration(to: .now).components
        let milliseconds = Double(time.seconds) * 1000 + Double(time.attoseconds) / 1e15
        print(String(format: "PASS %d desktop rules, browser context, model allowlist and early-launch gating. Mean rule time %.3f ms.",
                     cases.count, milliseconds / Double(50 * cases.count)))

        precondition(CommunicationCommand.phone("+1 (202) 555-0142") == "12025550142")
        precondition(CommunicationCommand.phone("2025550142") == nil)
        precondition(CommunicationCommand.phone("+12025550142?text=surprise") == nil)
        precondition(CommunicationCommand.parse("don't send to Ria on Messages saying hello") == nil)
        precondition(DesktopControl.nearApplication("spotfy", candidates: ["spotify", "terminal"]) == "spotify")
        precondition(DesktopControl.nearApplication("notes", candidates: ["noted", "noter"]) == nil)
        precondition(BrowserAutomation.host("www.youtube.com", matches: "youtube.com"))
        precondition(!BrowserAutomation.host("youtube.com.example.org", matches: "youtube.com"))
        precondition(YouTubeCommand.channelSection(URL(string: "https://www.youtube.com/@example/playlists")!, section: "videos")?.path == "/@example/videos")
        precondition(YouTubeCommand.channelSection(URL(string: "https://www.youtube.com/watch?v=example")!, section: "videos") == nil)
        precondition(YouTubeCommand.channelSection(URL(string: "https://youtube.com.example.org/@example")!, section: "videos") == nil)
        let track = SpotifyQuery(title: "Nights", artist: "Frank Ocean", kind: .track)
        let correct = SpotifyCatalog.Item(name: "Nights", uri: "spotify:track:1234567890123456789012", artists: [.init(name: "Frank Ocean")])
        let different = SpotifyCatalog.Item(name: "Nights", uri: "spotify:track:abcdefghijklmnopqrstuv", artists: [.init(name: "Another Artist")])
        let wrongScheme = SpotifyCatalog.Item(name: "Nights", uri: "https://example.org", artists: [.init(name: "Frank Ocean")])
        if case .found(let uri) = SpotifyCatalog.select([different, wrongScheme, correct], for: track) {
            precondition(uri == correct.uri)
        } else { preconditionFailure("Expected one exact Spotify track and artist.") }
        if case .ambiguous = SpotifyCatalog.select([different, correct], for: SpotifyQuery(title: "Nights", artist: nil, kind: .track)) {
            print("PASS exact Spotify matches, destination URL checks, and ambiguous-match rejection.")
        } else { preconditionFailure("Spotify should decline an ambiguous song name.") }
        let song = MusicRequest(title: "Nights", artist: "Frank Ocean", destination: .youtube)
        let topic = YouTubeSongSearch.Video(id: "abcdefghijk", title: "Nights", channel: "Frank Ocean - Topic")
        let cover = YouTubeSongSearch.Video(id: "12345678901", title: "Nights", channel: "Another Artist")
        precondition(YouTubeSongSearch.select([cover, topic], for: song) == topic)
        precondition(YouTubeSongSearch.select([cover], for: song) == nil)
        precondition(YouTubeSongSearch.Video(id: "https://bad", title: song.title, channel: "Frank Ocean").watchURL == nil)
        if let fixture = ProcessInfo.processInfo.environment["KIDRAH_YOUTUBE_FIXTURE"] {
            let html = try! String(contentsOfFile: fixture, encoding: .utf8)
            let results = YouTubeSongSearch.parse(html)
            let video = YouTubeSongSearch.select(results, for: song)
            precondition(video?.watchURL?.host == "www.youtube.com", "YouTube did not resolve the public sample song")
            print("PASS public YouTube fixture resolves \(video!.title) by \(video!.channel).")
        }
        print("PASS song matching and ambiguous music results.")
        precondition(BrowserAutomation.isYouTubePlayback(URL(string: "https://www.youtube.com/watch?v=sample")!))
        precondition(BrowserAutomation.isYouTubePlayback(URL(string: "https://music.youtube.com/watch?v=sample")!))
        precondition(!BrowserAutomation.isYouTubePlayback(URL(string: "https://www.youtube.com/results")!))
        precondition(!BrowserAutomation.isYouTubePlayback(URL(string: "https://youtube.com.example.test/watch?v=sample")!))
        if ProcessInfo.processInfo.environment["KIDRAH_TEST_LOCAL_PLAYBACK"] == "1" {
            try! checkLocalPlayback()
        }
        try! checkNotionCatalog()

        let control = DesktopControl()
        for phrase in ["open YouTube", "press enter", "click the submit button", "send it",
                       "send to Ria on Messages saying hello", "send the draft to Ria on Messages", "send to Ria on WhatsApp saying hello",
                       "join General voice on Discord", "play Nights by Frank Ocean on Spotify",
                       "open Notion page Study Guide", "tell my Claude Code instance in Work to run tests"] {
            let output = await control.run(DesktopCommand.plan(phrase)!, localOnly: true)
            precondition(!output.isEmpty)
            precondition(output.contains("Allow music streaming") || output.contains("Local-only") || output.contains("Return can submit") || output.contains("private draft"),
                         "The private mode let a restricted action through for \(phrase): \(output)")
        }
        let stillPrivate = await control.run([.networkAction], localOnly: true, musicStreaming: true)
        precondition(stillPrivate.contains("private draft"))
        print("PASS local-only desktop execution blocks browser navigation, clicks, send, and submit keys.")
    }

    @MainActor
    private static func checkLocalPlayback() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "kidrah-playback-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 32_000)!
        buffer.frameLength = 32_000
        buffer.floatChannelData![0].update(repeating: 0, count: 32_000)
        let file = try AVAudioFile(forWriting: folder.appending(path: "Silence.wav"), settings: format.settings)
        try file.write(from: buffer)
        file.close()
        let player = PrivateMusic(folder: folder)
        guard case .played = try player.play(.init(title: "Silence", artist: nil, destination: .local)) else {
            preconditionFailure("Could not start the local player.")
        }
        let pause = try player.run(.pause)
        let resume = try player.run(.resume)
        precondition(pause == "Paused local playback." && resume == "Playing local music.")
        _ = try player.run(.pause)
        print("PASS native local playback pauses and resumes the selected file.")
    }

    private static func checkNotionCatalog() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "kidrah-test-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: file) }
        var db: OpaquePointer?
        precondition(sqlite3_open(file.path, &db) == SQLITE_OK)
        let sql = """
        CREATE TABLE block (id TEXT, type TEXT, properties TEXT);
        INSERT INTO block VALUES ('dfc1b21f-9ccd-4f23-8259-dc93691aa48e','page','{"title":[["Study "],["Guide"]]}');
        INSERT INTO block VALUES ('9cc84e80-0e50-48a6-a51d-8e2da213fd68','collection_view_page','{"title":[["Study Guide"]]}');
        INSERT INTO block VALUES ('1a3eef00-a76d-4fc7-9ced-072bd24dc940','page','{"title":[["Duplicate"]]}');
        INSERT INTO block VALUES ('e15258c2-8f9b-4e8b-a059-be54dfa20580','page','{"title":[["Duplicate"]]}');
        """
        precondition(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(db)
        precondition(PersonalDestination.notionURL(name: "Study Guide", database: false, file: file)?.path ==
                         "/dfc1b21f9ccd4f238259dc93691aa48e")
        precondition(PersonalDestination.notionURL(name: "Study Guide", database: true, file: file)?.path ==
                         "/9cc84e800e5048a6a51d8e2da213fd68")
        precondition(PersonalDestination.notionURL(name: "Duplicate", database: false, file: file) == nil)
        print("PASS Notion’s read-only cache matching and duplicate title rejection.")
    }

}
