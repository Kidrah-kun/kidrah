import Foundation

enum DesktopCommand: Equatable {
    enum Folder: String, CaseIterable { case home, desktop, documents, downloads, applications, pictures, movies, trash, screenshots, musicLibrary }
    enum Scroll: String { case up, down, top, bottom }
    enum Volume: Equatable { case up, down, mute, unmute, set(Int) }
    enum Media: String { case pause, resume, toggle, next, previous }
    enum Shortcut: String, CaseIterable {
        case newWindow, newTab, closeWindow, closeTab, nextTab, previousTab
        case reload, back, forward, find, selectAll, copy, cut, paste, undo, redo
        case save, print, zoomIn, zoomOut, resetZoom, escape, tab, enter, minimize, fullscreen
        case space, backspace, deleteForward, left, right, up, down, reopenTab, hide, addressBar, spotlight
        case switchApp, nextWindow, selectLineStart, selectLineEnd, deleteWord, deleteLine, bold, italic, emoji, regionScreenshot
    }

    case open(String), close(String), quit(String), folder(Folder), type(String)
    case scroll(Scroll, Int), volume(Volume), media(Media, String?), namedMedia(Media, String), song(MusicRequest)
    case shortcut(Shortcut), screenshot, darkMode, lock, sleepDisplay, showDesktop, openDraft, emptyTrash
    case newItem(inApp: String, kind: String)
    case click(String), nth(Int, String), networkAction
    case browser(ChromeCommand), namedTab(URL, close: Bool)
    case communication(CommunicationCommand), spotify(SpotifyQuery), personal(PersonalDestination), youtube(YouTubeCommand)
    case searchInApp(String, String), claude(ClaudeHandoff)

    // The model may name a fixed reversible action. Every argument-bearing action is parsed locally.
    static func earlyOpening(_ raw: String) -> String? {
        guard let app = capture(#"(?i)^(?:open|launch|switch to)\s+(finder|calculator|textedit|text edit|dictionary|activity monitor|preview|quicktime player)\s+(?:and then|then|and)\s+\S"#, in: raw),
              raw.range(of: #"(?i)\b(?:never mind|cancel|no wait|actually|instead|don['’]t)\b"#, options: .regularExpression) == nil else { return nil }
        return app.lowercased()
    }

    static func modelSelection(_ key: String) -> Self? {
        switch key {
        case "scroll up": .scroll(.up, 1)
        case "scroll down": .scroll(.down, 1)
        case "go to the top": .scroll(.top, 1)
        case "go to the bottom": .scroll(.bottom, 1)
        case "volume up": .volume(.up)
        case "volume down": .volume(.down)
        case "mute volume": .volume(.mute)
        case "unmute volume": .volume(.unmute)
        case "pause the music": .media(.pause, nil)
        case "resume the music": .media(.resume, nil)
        case "next song": .media(.next, nil)
        case "previous song": .media(.previous, nil)
        default: nil
        }
    }

    private static func requestBody(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"(?i)^(?:(?:can|could|would) you\s+(?:please[, ]+)?|please[, ]+)"#,
                                  with: "", options: .regularExpression)
    }

    static func plan(_ raw: String, site: String? = nil) -> [Self]? {
        let text = requestBody(raw)
        guard !text.isEmpty, text.count <= 1_500 else { return nil }
        if case .type(let literal) = ScreenCommand.parse(text) { return [.type(literal)] }
        if let communication = CommunicationCommand.parse(text) { return [.communication(communication)] }
        if let handoff = ClaudeHandoff.parse(text) { return [.claude(handoff)] }

        // A dictation payload is opaque. Once its clause starts, conjunctions belong to the text.
        let divider = try! NSRegularExpression(
            pattern: #"(?i)\s*(?:,\s*(?:and then|then)?\s*|\s+(?:and then|then|and)\s+)(?=(?:open|launch|switch to|go to|type|scroll|press|hit|search|find|play|pause|resume|click|take|set|close|quit)\b)"#)
        let matches = divider.matches(in: text, range: NSRange(text.startIndex..., in: text))
        var clauses: [String] = []
        var start = text.startIndex
        for match in matches {
            guard let separator = Range(match.range, in: text) else { continue }
            let current = String(text[start..<separator.lowerBound])
            if case .type = ScreenCommand.parse(current) { break }
            clauses.append(current)
            start = separator.upperBound
        }
        clauses.append(String(text[start...]))
        guard clauses.count <= 5 else { return nil }
        var currentSite = site
        let parsed = clauses.compactMap { clause -> Self? in
            let command = parse(clause, site: currentSite)
            if case .browser(let browser) = command { currentSite = browser.url.host }
            if case .open = command { currentSite = nil }
            return command
        }
        return parsed.count == clauses.count ? parsed : nil
    }

    private static func parse(_ raw: String, site: String?) -> Self? {
        let raw = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if case .type(let literal) = ScreenCommand.parse(raw) { return .type(literal) }
        let text = requestBody(raw)
        let key = text.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines))
        switch key {
        case "open my draft", "open local draft", "open kidrah draft": return .openDraft
        case "open music library", "open local music folder", "open kidrah music": return .folder(.musicLibrary)
        case "take a screenshot", "take screenshot", "screenshot", "screenshot lo": return .screenshot
        case "toggle dark mode", "switch appearance": return .darkMode
        case "lock screen", "lock the screen", "lock my mac": return .lock
        case "sleep display", "sleep the display", "turn off the display": return .sleepDisplay
        case "show desktop", "show the desktop": return .showDesktop
        case "empty trash", "empty the trash": return .emptyTrash
        case "volume up", "turn it up", "turn up the volume", "turn the volume up", "raise the volume", "louder", "volume badhao": return .volume(.up)
        case "volume down", "turn it down", "turn down the volume", "turn the volume down", "lower the volume", "quieter": return .volume(.down)
        case "mute", "mute volume", "mute the volume", "mute speakers": return .volume(.mute)
        case "unmute", "unmute volume", "unmute the volume", "unmute speakers": return .volume(.unmute)
        case "maximum volume", "max volume": return .volume(.set(100))
        case "half volume": return .volume(.set(50))
        case "pause", "pause it", "pause music", "pause playback", "pause the music", "pause the video": return .media(.pause, nil)
        case "resume", "resume music", "resume playback", "resume the music", "resume the video", "unpause", "unpause music",
             "unpause it", "unpause the music", "unpause the video", "continue playing", "continue playing music": return .media(.resume, nil)
        case "play music", "play some music", "play a song": return .media(.resume, nil)
        case "play", "play pause", "play/pause", "toggle playback": return .media(.toggle, nil)
        case "next song", "next track", "skip song", "skip this track", "skip to the next song", "skip this song", "next video": return .media(.next, nil)
        case "previous song", "previous track", "previous video": return .media(.previous, nil)
        case "send", "send it", "send the text", "submit", "submit it", "bhej do",
             "mute me", "unmute me", "deafen", "undeafen", "leave the call", "hang up":
            return .networkAction
        case "scroll up": return .scroll(.up, 1)
        case "scroll down": return .scroll(.down, 1)
        case "go to the top", "scroll to the top", "scroll top": return .scroll(.top, 1)
        case "go to the bottom", "scroll to the bottom", "scroll bottom": return .scroll(.bottom, 1)
        default: break
        }
        if let amount = capture(#"^(?:set )?(?:the )?volume (?:to |at )?(\d{1,3})(?: ?percent|%)?$"#, in: key),
           let value = Int(amount), (0...100).contains(value) { return .volume(.set(value)) }
        if let direction = capture(#"^scroll (up|down)(?: a lot| a little| one page| two pages)$"#, in: key),
           let scroll = Scroll(rawValue: direction) {
            return .scroll(scroll, key.hasSuffix("a little") ? 0 : key.hasSuffix("a lot") || key.hasSuffix("two pages") ? 2 : 1)
        }
        let itemPattern = #"(?i)^(?:open |make |create )?(?:a )?new (note|document|window|tab) in (?:the )?(.+?)[.!?]?$"#
        if let kind = capture(itemPattern, in: text), let app = capture(itemPattern, in: text, group: 2) {
            return .newItem(inApp: app, kind: kind.lowercased())
        }
        if let shortcut = shortcuts[key] { return .shortcut(shortcut) }
        if let name = capture(#"(?i)^(?:close|switch to|focus) (?:the )?(.+?) tab[.!?]?$"#, in: text),
           let target = ChromeCommand.parse("open " + name)?.url {
            return .namedTab(target, close: key.hasPrefix("close "))
        }
        if let app = capture(#"(?i)^search (spotify|notion|obsidian|slack|discord|linear|finder) for .+"#, in: text),
           let query = capture(#"(?i)^search \S+ for (.+)$"#, in: text) {
            return .searchInApp(app.lowercased(), query)
        }
        if let communication = CommunicationCommand.parse(text) { return .communication(communication) }
        let mediaPattern = #"^(pause|resume|unpause|play|next|previous)(?: (?:the )?(?:song|track|video|music))?(?: (?:on|in))? (spotify|apple music|music|youtube(?: music)?|kidrah music)$"#
        if let verb = capture(mediaPattern, in: key), let service = capture(mediaPattern, in: key, group: 2),
           let operation = Media(rawValue: ["play", "unpause"].contains(verb) ? "resume" : verb) {
            return .namedMedia(operation, service == "youtube music" ? "youtube" : service)
        }
        if let spotify = SpotifyQuery.parse(text) {
            if spotify.kind != .track { return .spotify(spotify) }
            return .song(.init(title: spotify.title, artist: spotify.artist, destination: .spotify))
        }
        if let destination = PersonalDestination.parse(text) { return .personal(destination) }
        if let youtube = YouTubeCommand.parse(text) { return .youtube(youtube) }
        if let name = capture(#"(?i)^(?:open|click(?: on)?|play|watch|select) (?:the )?(first|second|third|fourth|fifth|sixth|last|[1-6](?:st|nd|rd|th)) (video|short|result|link|item|one)s?[.!?]?$"#, in: text, group: 1),
           let kind = capture(#"(?i)\b(video|short|result|link|item|one)s?[.!?]?$"#, in: text) {
            let order = ["first": 1, "second": 2, "third": 3, "fourth": 4, "fifth": 5, "sixth": 6, "last": -1]
            return .nth(order[name.lowercased()] ?? Int(name.prefix(1)) ?? 1, kind.lowercased())
        }
        if key.range(of: #"^(?:send\b|submit\b|join\b.*\b(?:voice|call)\b|open\b.*\b(?:chat|conversation|dm) with\b|tell\b.*\b(?:claude|ghostty)\b)"#, options: .regularExpression) != nil {
            return .networkAction
        }
        if let target = capture(#"(?i)^(?:click(?: on)?|tap(?: on)?)\s+(.+)$"#, in: text) {
            return .click(target.trimmingCharacters(in: .punctuationCharacters.union(.whitespaces)))
        }
        if let request = MusicRequest.parse(text) { return .song(request) }
        if let browser = ChromeCommand.parse(text, site: site) { return .browser(browser) }
        if let name = capture(#"(?i)^(?:open|launch|switch to|bring up)\s+(.+?)[.!?]*$"#, in: text) {
            let folderName = name.lowercased().replacingOccurrences(of: #"^(?:my|the)\s+|\s+folder$"#, with: "", options: .regularExpression)
            if let folder = Folder(rawValue: folderName) { return .folder(folder) }
            return .open(name)
        }
        if let name = capture(#"(?i)^close (.+?)[.!?]*$"#, in: text) { return .close(name) }
        if let name = capture(#"(?i)^(?:quit|exit) (.+?)[.!?]*$"#, in: text) { return .quit(name) }
        return nil
    }

    private static func capture(_ pattern: String, in text: String, group: Int = 1) -> String? {
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: group), in: text) else { return nil }
        return String(text[range])
    }

    private static let shortcuts: [String: Shortcut] = [
        "new window": .newWindow, "open new window": .newWindow, "new tab": .newTab, "open a new tab": .newTab,
        "close window": .closeWindow, "close this window": .closeWindow,
        "close tab": .closeTab, "close this tab": .closeTab, "next tab": .nextTab, "previous tab": .previousTab,
        "reload": .reload, "refresh": .reload, "go back": .back, "go forward": .forward,
        "find on page": .find, "find on this page": .find, "select all": .selectAll, "copy": .copy,
        "cut": .cut, "paste": .paste, "undo": .undo, "redo": .redo, "save": .save, "print": .print,
        "zoom in": .zoomIn, "zoom out": .zoomOut, "reset zoom": .resetZoom, "escape": .escape,
        "press escape": .escape, "press tab": .tab, "hit tab": .tab, "press enter": .enter,
        "hit enter": .enter, "press return": .enter, "minimize": .minimize, "full screen": .fullscreen,
        "fullscreen": .fullscreen, "toggle full screen": .fullscreen,
        "press space": .space, "space bar": .space, "press backspace": .backspace, "press delete": .deleteForward,
        "press left arrow": .left, "press right arrow": .right, "press up arrow": .up, "press down arrow": .down,
        "reopen closed tab": .reopenTab, "reopen the closed tab": .reopenTab, "hide this app": .hide,
        "focus address bar": .addressBar, "focus the address bar": .addressBar, "open spotlight": .spotlight,
        "switch app": .switchApp, "switch apps": .switchApp, "next window": .nextWindow,
        "select to start of line": .selectLineStart, "select to end of line": .selectLineEnd,
        "delete word": .deleteWord, "delete line": .deleteLine,
        "bold": .bold, "italic": .italic, "open emoji picker": .emoji, "screenshot a region": .regionScreenshot
    ]
}
