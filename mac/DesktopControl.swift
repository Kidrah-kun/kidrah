import AppKit
import ApplicationServices
import Carbon

@MainActor
final class DesktopControl {
    private static let privateApps: Set<String> = [
        "com.apple.finder", "com.apple.calculator", "com.apple.TextEdit", "com.apple.systempreferences",
        "com.apple.ActivityMonitor", "com.apple.DiskUtility", "com.apple.Dictionary", "com.apple.Preview",
        "com.apple.QuickTimePlayerX"
    ]
    private static let aliases = [
        "finder": "com.apple.finder", "calculator": "com.apple.calculator", "calc": "com.apple.calculator",
        "textedit": "com.apple.TextEdit", "text edit": "com.apple.TextEdit", "system settings": "com.apple.systempreferences",
        "settings": "com.apple.systempreferences", "activity monitor": "com.apple.ActivityMonitor",
        "dictionary": "com.apple.Dictionary", "preview": "com.apple.Preview", "quicktime": "com.apple.QuickTimePlayerX",
        "quicktime player": "com.apple.QuickTimePlayerX", "disk utility": "com.apple.DiskUtility",
        "music": "com.apple.Music", "apple music": "com.apple.Music", "spotify": "com.spotify.client",
        "chrome": "com.google.Chrome", "google chrome": "com.google.Chrome", "safari": "com.apple.Safari",
        "discord": "com.hnc.Discord", "messages": "com.apple.MobileSMS", "notes": "com.apple.Notes"
    ]
    private static let privacyMessage = "Local-only mode keeps this action inside Kidrah. You can review it here."
    private lazy var spotify = SpotifyCatalog(credentialsFile: Self.privateData.appending(path: "spotify.local.json"))
    private var lastAppContext: (name: String, pid: pid_t, until: Date)?
    private lazy var privateMusic = PrivateMusic(folder: Self.musicDirectory)
    private var songPlayer: MusicRequest.Destination?
    private var lastYouTubePlayer: URL?
    private var pausedPlayer: MusicRequest.Destination?
    private var lastBrowserContext: (host: String, until: Date)?
    var recentSite: String? {
        guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.google.Chrome",
              let context = lastBrowserContext, context.until > .now else { return nil }
        return context.host
    }

    struct Result {
        let message: String
        let ok: Bool
        init(_ message: String, ok: Bool = true) { self.message = message; self.ok = ok }
    }

    func openEarly(_ name: String) async -> String? {
        let result = await execute(.open(name), localOnly: true)
        return result.ok ? result.message : nil
    }

    func remainsFrontmost(_ name: String) -> Bool {
        guard let url = application(named: name, localOnly: true),
              let identifier = Bundle(url: url)?.bundleIdentifier else { return false }
        return NSWorkspace.shared.frontmostApplication?.bundleIdentifier == identifier
    }

    func run(_ commands: [DesktopCommand], localOnly: Bool, musicStreaming: Bool = false) async -> String {
        var replies: [String] = []
        for command in commands {
            let result = await execute(command, localOnly: localOnly, musicStreaming: musicStreaming)
            replies.append(result.message)
            if !result.ok || Task.isCancelled { break }
        }
        return replies.joined(separator: " ")
    }

    private func execute(_ command: DesktopCommand, localOnly: Bool, musicStreaming: Bool = false) async -> Result {
        switch command {
        case .open(let name):
            guard let url = application(named: name, localOnly: localOnly, forgiving: true) else {
                return Result(localOnly ? "I couldn’t match a local app named \(name)." : "I couldn’t find an app named \(name).", ok: false)
            }
            do {
                let operation = NSWorkspace.OpenConfiguration()
                operation.activates = true
                let app = try await NSWorkspace.shared.openApplication(at: url, configuration: operation)
                let deadline = ContinuousClock.now.advanced(by: .milliseconds(850))
                while NSWorkspace.shared.frontmostApplication?.processIdentifier != app.processIdentifier,
                      ContinuousClock.now < deadline, !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(35))
                }
                guard NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier else {
                    return Result("I opened \(app.localizedName ?? name). Click its window before running the next command.", ok: false)
                }
                lastAppContext = (name.lowercased(), app.processIdentifier, .now.addingTimeInterval(120))
                lastBrowserContext = nil
                return Result("Opened \(app.localizedName ?? name).")
            } catch { return Result("I couldn’t open \(name).", ok: false) }
        case .close(let name), .quit(let name):
            guard let url = application(named: name, localOnly: localOnly),
                  let bundle = Bundle(url: url)?.bundleIdentifier,
                  let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first else {
                return Result("I couldn’t find \(name) running.", ok: false)
            }
            if case .quit = command {
                guard bundle != "com.apple.finder" else { return Result("Use close Finder to close its window.", ok: false) }
                return app.terminate() ? Result("Asked \(name) to quit.") : Result("I couldn’t quit \(name).", ok: false)
            }
            let root = AXUIElementCreateApplication(app.processIdentifier)
            guard AXIsProcessTrusted(),
                  let window = Self.element(root, kAXFocusedWindowAttribute),
                  let button = Self.element(window, kAXCloseButtonAttribute),
                  AXUIElementPerformAction(button, kAXPressAction as CFString) == .success else {
                return Result("I couldn’t close the window in \(name).", ok: false)
            }
            return Result("Closed the window in \(name).")
        case .newItem(let name, let kind):
            let opened = await execute(.open(name), localOnly: localOnly)
            guard opened.ok, let app = focusedApp(localOnly: localOnly),
                  let selected = application(named: name, localOnly: localOnly),
                  Bundle(url: selected)?.bundleIdentifier == app.bundleIdentifier, !Self.isTerminal(app.bundleIdentifier) else {
                return Result("I couldn’t verify the app for the new \(kind).", ok: false)
            }
            let (key, flags) = Self.key(for: kind == "tab" ? .newTab : .newWindow)
            return Self.postKey(key, flags: flags, to: app) ? Result("Requested a new \(kind) in \(name).") :
                Result(TypingFailure.permission.rawValue, ok: false)
        case .emptyTrash:
            let alert = NSAlert()
            alert.messageText = "Empty the Trash?"
            alert.informativeText = "Finder will permanently remove the items currently in the Trash."
            alert.alertStyle = .warning
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Empty Trash").hasDestructiveAction = true
            NSApp.activate()
            guard alert.runModal() == .alertSecondButtonReturn else { return Result("Kept the Trash as it was.", ok: false) }
            return await NativeAutomation.run(#"tell application id "com.apple.finder" to empty trash"#) != nil
                ? Result("Finder emptied the Trash.") : Result("Finder couldn’t confirm that the Trash was emptied.", ok: false)
        case .folder(let folder):
            let home = FileManager.default.homeDirectoryForCurrentUser
            let url: URL
            switch folder {
            case .home: url = home
            case .desktop: url = home.appending(path: "Desktop")
            case .documents: url = home.appending(path: "Documents")
            case .downloads: url = home.appending(path: "Downloads")
            case .applications: url = URL(fileURLWithPath: "/Applications")
            case .pictures: url = home.appending(path: "Pictures")
            case .movies: url = home.appending(path: "Movies")
            case .trash: url = home.appending(path: ".Trash")
            case .screenshots: url = Self.screenshotDirectory
            case .musicLibrary: url = Self.musicDirectory
            }
            if folder == .screenshots || folder == .musicLibrary {
                try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
            }
            let label = folder == .musicLibrary ? "Kidrah Music" : folder.rawValue
            return NSWorkspace.shared.open(url) ? Result("Opened \(label).") :
                Result("I couldn’t open \(label).", ok: false)
        case .openDraft:
            guard FileManager.default.fileExists(atPath: Self.draftFile.path) else {
                return Result("Dictate something first to create your local draft.", ok: false)
            }
            NSWorkspace.shared.activateFileViewerSelecting([Self.draftFile])
            return Result("I showed your local draft in Finder.")
        case .type(let text):
            if localOnly {
                do {
                    guard text.count <= 1_200 else { return Result(TypingFailure.invalidText.rawValue, ok: false) }
                    try Self.writePrivateDraft(text)
                    return Result("Saved that to your local Kidrah draft.")
                } catch { return Result("I couldn’t save a local draft.", ok: false) }
            }
            do {
                let target = try TypingTarget.capture()
                try await target.insert(text)
                return Result("I typed that in \(target.app.localizedName ?? "the app").")
            } catch { return Result(error.localizedDescription, ok: false) }
        case .scroll(let direction, let pages):
            guard let app = focusedApp(localOnly: localOnly) else { return Result(Self.privacyMessage, ok: false) }
            if direction == .top || direction == .bottom {
                return Self.postKey(direction == .top ? kVK_UpArrow : kVK_DownArrow, flags: .maskCommand, to: app)
                    ? Result("Scrolled to the \(direction.rawValue).") : Result(TypingFailure.permission.rawValue, ok: false)
            }
            guard AXIsProcessTrusted(), CGPreflightPostEventAccess(),
                  let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                      wheel1: Int32((direction == .up ? 1 : -1) * (pages == 0 ? 140 : 595 * pages)),
                                      wheel2: 0, wheel3: 0) else { return Result(TypingFailure.permission.rawValue, ok: false) }
            event.location = CGEvent(source: nil)?.location ?? .zero
            guard let window = Self.element(AXUIElementCreateApplication(app.processIdentifier), kAXFocusedWindowAttribute),
                  let geometry = Self.frame(window) else { return Result("Click the window you want to scroll.", ok: false) }
            event.location = CGPoint(x: geometry.midX, y: geometry.midY)
            event.postToPid(app.processIdentifier)
            return Result("Scrolled \(direction.rawValue).")
        case .shortcut(let shortcut):
            if shortcut == .regionScreenshot {
                return await captureRegion()
            }
            if shortcut == .spotlight || shortcut == .switchApp {
                let (key, flags) = Self.key(for: shortcut)
                return Self.postKey(key, flags: flags, to: nil) ? Result("Done.") : Result(TypingFailure.permission.rawValue, ok: false)
            }
            guard shortcut != .enter || !localOnly else { return Result("Return can submit data. Use the keyboard yourself.", ok: false) }
            guard !localOnly || ![.print, .paste, .copy, .cut, .save, .reload, .back, .forward].contains(shortcut) else {
                return Result(Self.privacyMessage, ok: false)
            }
            guard let app = focusedApp(localOnly: localOnly) else { return Result(Self.privacyMessage, ok: false) }
            guard !Self.isTerminal(app.bundleIdentifier), !IsSecureEventInputEnabled() else {
                return Result("Keyboard shortcuts are unavailable in this field.", ok: false)
            }
            let (key, flags) = Self.key(for: shortcut)
            return Self.postKey(key, flags: flags, to: app) ? Result("Done.") : Result(TypingFailure.permission.rawValue, ok: false)
        case .volume(let operation): return await Self.volume(operation)
        case .song(let request):
            return await playSong(request, streaming: musicStreaming || !localOnly)
        case .media(let operation, let title):
            if let title {
                return await playSong(.init(title: title, artist: nil, destination: .automatic),
                                      streaming: musicStreaming || !localOnly)
            }
            if operation == .pause || operation == .resume {
                return await controlPlayback(operation)
            }
            let service = Self.serviceName(songPlayer)
            if songPlayer == .local || (localOnly && (!musicStreaming || service == nil)) {
                return playLocalControl(operation)
            }
            return await media(operation, service: service)
        case .namedMedia(let operation, let service):
            if service == "kidrah music" { return playLocalControl(operation) }
            if operation == .pause || operation == .resume {
                return await controlPlayback(operation, service: service)
            }
            guard !localOnly || musicStreaming else { return Result(Self.musicPermission, ok: false) }
            return await media(operation, service: service)
        case .screenshot:
            guard CGPreflightScreenCaptureAccess() else {
                return Result("Allow Kidrah in macOS Screen Recording settings to take screenshots.", ok: false)
            }
            let directory = Self.screenshotDirectory
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
            } catch { return Result("I couldn’t create the local screenshots folder.", ok: false) }
            let file = directory.appending(path: "Screenshot-\(UUID().uuidString).png")
            let result = await Self.process("/usr/sbin/screencapture", ["-x", file.path])
            return result != nil && FileManager.default.fileExists(atPath: file.path) ? Result("Saved a local screenshot.") :
                Result("I couldn’t capture the screen.", ok: false)
        case .darkMode:
            let script = #"tell application "System Events" to tell appearance preferences to set dark mode to not dark mode"#
            return await Self.process("/usr/bin/osascript", ["-e", script]) != nil ? Result("Toggled dark mode.") :
                Result("Allow Kidrah to control System Events in macOS Automation settings.", ok: false)
        case .lock:
            let locked = Self.postKey(kVK_ANSI_Q, flags: [.maskControl, .maskCommand], to: nil)
            return locked ? Result("Locking the screen.") : Result(TypingFailure.permission.rawValue, ok: false)
        case .sleepDisplay:
            return await Self.process("/usr/bin/pmset", ["displaysleepnow"]) != nil ? Result("Display sleeping.") :
                Result("I couldn’t put the display to sleep.", ok: false)
        case .showDesktop:
            return Self.postKey(kVK_F11, flags: [], to: nil) ? Result("Toggled Show Desktop.") :
                Result(TypingFailure.permission.rawValue, ok: false)
        case .browser(let browser):
            guard !localOnly else { return Result("Local-only mode is on. The website and search query stayed private.", ok: false) }
            var destination = browser
            if let query = browser.implicitSearch {
                if let context = lastAppContext, context.until > .now,
                   context.pid == NSWorkspace.shared.frontmostApplication?.processIdentifier,
                   Self.searchableApps.contains(context.name) {
                    return await searchApp(context.name, for: query, localOnly: false)
                }
                if let active = await BrowserAutomation.currentURL(),
                   let search = ChromeCommand.parse("search for " + query, site: active.host) {
                    destination = search
                }
            }
            guard await BrowserAutomation.navigate(destination.url, chromeOnly: destination.chromeOnly,
                                                 reuseSite: destination.search) else {
                return Result("I couldn’t open that page in the browser.", ok: false)
            }
            if let host = destination.url.host { lastBrowserContext = (host, .now.addingTimeInterval(120)) }
            lastAppContext = nil
            return Result(destination.response)
        case .namedTab(let url, let close):
            guard !localOnly else { return Result(Self.privacyMessage, ok: false) }
            guard await BrowserAutomation.performNamedTab(close: close, url: url) else {
                return Result("I couldn’t identify a unique matching tab. Check the browser or try naming a more specific site.", ok: false)
            }
            return Result(close ? "Closed the matching tab." : "Switched to the matching tab.")
        case .communication(let action):
            guard !localOnly else { return Result("Local-only mode is on. Enable external destinations to use messaging and Discord.", ok: false) }
            switch action {
            case .open(let service, let recipient):
                let name = service == .messages ? "Messages" : "WhatsApp"
                return await MessageAutomation.open(service, recipient: recipient)
                    ? Result("Opened \(recipient) in \(name).")
                    : Result("I couldn’t verify that chat in \(name). Check its exact name or international number.", ok: false)
            case .send(let service, let recipient, let body):
                return await MessageAutomation.send(service, recipient: recipient, text: body) != nil
                    ? Result("Sent the message to \(recipient).")
                    : Result("I couldn’t confirm the send to \(recipient). Check the conversation before retrying.", ok: false)
            case .sendDraft(let service, let recipient):
                return await ChatAccessibility.sendDraft(service, to: recipient)
                    ? Result("Sent the existing draft to \(recipient).")
                    : Result("I couldn’t confirm the draft was sent to \(recipient). Check the conversation before retrying.", ok: false)
            case .discord(let action, let explicit):
                guard explicit || NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.hnc.Discord" else {
                    return Result("Name Discord or bring it forward for that voice command.", ok: false)
                }
                if let reply = await DiscordAutomation.run(action) { return Result(reply) }
                return Result("I couldn’t confirm that Discord voice change. Check Discord and its Accessibility access.", ok: false)
            }
        case .claude(let handoff):
            guard !localOnly else { return Result(Self.privacyMessage, ok: false) }
            return await handoff.stage() ? Result("Placed the prompt in the Claude Code tab for \(handoff.workspace). Review it there and press Return to run.") :
                Result("I couldn’t find one Ghostty tab titled Claude Code for that workspace.", ok: false)
        case .personal(let destination):
            guard !localOnly else { return Result(Self.privacyMessage, ok: false) }
            return await destination.open() ? Result("Opened the requested item.") :
                Result("I couldn’t find one exact match in the app’s local data.", ok: false)
        case .youtube(let command):
            guard !localOnly else { return Result(Self.privacyMessage, ok: false) }
            if let reply = await YouTubeAutomation.run(command) { return Result(reply) }
            return Result("I couldn’t resolve that YouTube destination.", ok: false)
        case .spotify(let query):
            guard !localOnly || musicStreaming else { return Result(Self.musicPermission, ok: false) }
            return await playSpotify(query)
        case .searchInApp(let app, let query):
            return await searchApp(app, for: query, localOnly: localOnly)
        case .click(let name):
            let app = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            guard !localOnly || app == "com.apple.calculator" else { return Result(Self.privacyMessage, ok: false) }
            return pressControl(named: name, ordinal: nil)
        case .nth(let ordinal, let kind):
            guard !localOnly else { return Result(Self.privacyMessage, ok: false) }
            return pressControl(named: kind, ordinal: ordinal)
        case .networkAction:
            return Result("Kidrah can prepare a private draft for you to review.", ok: false)
        }
    }

    private static let searchableApps: Set<String> = ["spotify", "notion", "obsidian", "slack", "discord", "linear", "finder"]

    private func searchApp(_ name: String, for query: String, localOnly: Bool) async -> Result {
        guard Self.searchableApps.contains(name), !query.isEmpty, query.count <= 600 else {
            return Result("I couldn’t identify that app search.", ok: false)
        }
        guard !localOnly || name == "finder" else { return Result(Self.privacyMessage, ok: false) }
        if name == "spotify" {
            guard let app = application(named: name, localOnly: false) else { return Result("Spotify isn’t installed.", ok: false) }
            var characters = CharacterSet.urlPathAllowed
            characters.remove(charactersIn: ":/?#%")
            guard let term = query.addingPercentEncoding(withAllowedCharacters: characters),
                  let url = URL(string: "spotify:search:" + term) else { return Result("I couldn’t read that search.", ok: false) }
            do {
                _ = try await NSWorkspace.shared.open([url], withApplicationAt: app, configuration: .init())
                return Result("Opened the search in Spotify.")
            } catch { return Result("Spotify couldn’t open that search.", ok: false) }
        }
        let opened = await execute(.open(name), localOnly: localOnly)
        guard opened.ok, let app = focusedApp(localOnly: localOnly),
              Self.postKey(kVK_ANSI_F, flags: .maskCommand, to: app) else {
            return Result("I couldn’t open the search field in \(name).", ok: false)
        }
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(650))
        repeat {
            if let target = try? TypingTarget.capture(), target.app.processIdentifier == app.processIdentifier,
               let role = Self.attribute(target.field, kAXSubroleAttribute) as? String, role == "AXSearchField" {
                do {
                    try await target.insert(query)
                    return Result("Entered the search in \(name).")
                } catch { break }
            }
            try? await Task.sleep(for: .milliseconds(45))
        } while !Task.isCancelled && ContinuousClock.now < deadline
        return Result("I couldn’t verify \(name)’s search field, so I left the search text in Kidrah.", ok: false)
    }

    private static let musicPermission = "To stream a song, turn on Allow music streaming in Kidrah Settings. Local files can play from Kidrah Music."

    private func playLocalControl(_ operation: DesktopCommand.Media) -> Result {
        do {
            let reply = try privateMusic.run(operation)
            if privateMusic.hasSelection {
                songPlayer = .local
                pausedPlayer = operation == .pause ? .local : nil
            }
            return Result(reply)
        }
        catch { return Result("I couldn’t play that local audio file.", ok: false) }
    }

    private func playSong(_ request: MusicRequest, streaming: Bool) async -> Result {
        if request.destination == .local || request.destination == .automatic {
            do {
                switch try privateMusic.play(request) {
                case .played(let reply):
                    pausedPlayer = nil
                    songPlayer = .local
                    return Result(reply)
                case .ambiguous:
                    return Result("More than one local file matches \(request.title). Include the artist or exact file name.", ok: false)
                case .missing:
                    if request.destination == .local {
                        return Result("I couldn’t find \(request.title) in the Kidrah Music folder.", ok: false)
                    }
                }
            } catch { return Result("I couldn’t read the local music library.", ok: false) }
        }
        guard streaming else { return Result(Self.musicPermission, ok: false) }
        switch request.destination {
        case .spotify:
            return await playSpotify(request.track)
        case .appleMusic:
            return await playAppleMusic(request)
        case .youtube:
            return await playYouTube(request)
        case .automatic:
            if [.appleMusic, .spotify].contains(songPlayer) ||
                NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.Music" ||
                NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.spotify.client" {
                let apple = songPlayer == .appleMusic || NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.Music"
                let result = apple ? await playAppleMusic(request) : await playSpotify(request.track, openSearchOnFailure: false)
                if result.ok { return result }
            }
            return await playYouTube(request)
        case .local:
            return Result("I couldn’t find the requested local song.", ok: false)
        }
    }

    private func playYouTube(_ request: MusicRequest) async -> Result {
        if let video = await YouTubeSongSearch.lookup(request), let url = video.watchURL,
           !Task.isCancelled, NSWorkspace.shared.open(url) {
            pausedPlayer = nil
            songPlayer = .youtube
            lastYouTubePlayer = url
            return Result("Opened \(video.title) on YouTube.")
        }
        guard !Task.isCancelled, NSWorkspace.shared.open(YouTubeSongSearch.searchURL(request)) else {
            return Result("I couldn’t open YouTube for that song.", ok: false)
        }
        return Result("Opened YouTube results for \(request.searchTerms). I couldn’t verify a single song to play.", ok: false)
    }

    private func playAppleMusic(_ request: MusicRequest) async -> Result {
        let title = NativeAutomation.string(request.title)
        let artist = request.artist.map { " and artist is " + NativeAutomation.string($0) } ?? ""
        let source = """
        with timeout of 5 seconds
            tell application id "com.apple.Music"
                set matches to every track of library playlist 1 whose name is \(title)\(artist)
                if (count of matches) is greater than 1 then return "ambiguous"
                if (count of matches) is 0 then return "missing"
                play item 1 of matches
                if player state is playing then return "playing"
                return "unverified"
            end tell
        end timeout
        """
        switch await NativeAutomation.run(source) {
        case "playing":
            pausedPlayer = nil
            songPlayer = .appleMusic
            return Result("Playing \(request.title) in Music.")
        case "ambiguous":
            return Result("Several songs in your Music library have that name. Include the artist.", ok: false)
        case "missing":
            return Result("I couldn’t find \(request.title) in your Music library.", ok: false)
        default:
            return Result("I couldn’t start that song in Music. Check macOS Automation access.", ok: false)
        }
    }

    private func playSpotify(_ query: SpotifyQuery, openSearchOnFailure: Bool = true) async -> Result {
        let spotifyID = "com.spotify.client"
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: spotifyID) else {
            return Result("Spotify isn’t installed.", ok: false)
        }
        let lookup = await spotify.lookup(query)
        if case .found(let uri) = lookup {
            let request = """
            with timeout of 5 seconds
                tell application id "com.spotify.client" to play track \(NativeAutomation.string(uri))
            end timeout
            """
            _ = await NativeAutomation.run(request)
            if let track = await checkSpotify(query, expectedURI: uri) {
                pausedPlayer = nil
                songPlayer = .spotify
                return Result("Spotify is playing \(track).")
            }
            return Result("I found the match, but Spotify didn’t confirm playback. Check macOS Automation and your Spotify account.", ok: false)
        }
        if case .ambiguous = lookup {
            return Result("Spotify returned multiple exact matches. Include the artist or specify the item type.", ok: false)
        }
        guard openSearchOnFailure else { return Result("I couldn’t resolve that song through Spotify’s catalog.", ok: false) }
        var characters = CharacterSet.urlPathAllowed
        characters.remove(charactersIn: ":/?#%")
        let words = [query.title, query.artist].compactMap { $0 }.joined(separator: " ")
        guard !Task.isCancelled, let term = words.addingPercentEncoding(withAllowedCharacters: characters),
              let url = URL(string: "spotify:search:" + term),
              (try? await NSWorkspace.shared.open([url], withApplicationAt: app, configuration: .init())) != nil else {
            return Result("Spotify couldn’t open the song search.", ok: false)
        }
        if query.kind == .track, let search = await AppAccessibility.activate(spotifyID) {
            var button: AXUIElement?
            _ = await search.wait {
                guard let window = search.window else { return false }
                let requested = [query.title, query.artist].compactMap { $0 }.joined(separator: " by ")
                let target = MusicRequest.normalized("Play " + requested)
                let matches = AppAccessibility.nodes(in: window).filter { node in
                    AppAccessibility.value(node, kAXRoleAttribute) as? String == kAXButtonRole &&
                    AppAccessibility.labels(node).contains { MusicRequest.normalized($0) == target } &&
                    AppAccessibility.supportsPress(node)
                }
                if matches.count == 1 { button = matches[0] }
                return button != nil
            }
            if let button, search.press(button), let track = await checkSpotify(query, expectedURI: nil) {
                pausedPlayer = nil
                songPlayer = .spotify
                return Result("Spotify is playing \(track).")
            }
        }
        return Result("Opened Spotify results for \(words). I couldn’t verify playback.", ok: false)
    }

    private func checkSpotify(_ query: SpotifyQuery, expectedURI: String?) async -> String? {
        let expected = expectedURI.flatMap { query.kind == .track ? $0 : nil }
        let condition = expected.map { "trackID is " + NativeAutomation.string($0) } ?? "true"
        let script = """
        with timeout of 3 seconds
            tell application id "com.spotify.client"
                repeat 6 times
                    if player state is playing then
                        set playingTrack to current track
                        set trackName to name of playingTrack
                        set trackArtist to artist of playingTrack
                        set trackID to id of playingTrack
                        if \(condition) then return trackName & linefeed & trackArtist & linefeed & trackID
                    end if
                    delay 0.10
                end repeat
                return ""
            end tell
        end timeout
        """
        guard let confirmed = await NativeAutomation.run(script) else { return nil }
        let fields = confirmed.components(separatedBy: .newlines)
        guard fields.count >= 3, !fields[0].isEmpty else { return nil }
        if let expectedURI, query.kind == .track { return fields[2] == expectedURI ? fields[0] : nil }
        if query.kind != .track { return fields[0] }
        guard MusicRequest.normalized(fields[0]) == MusicRequest.normalized(query.title),
              query.artist.map({ MusicRequest.normalized($0) == MusicRequest.normalized(fields[1]) }) ?? true else { return nil }
        return fields[0]
    }

    private func captureRegion() async -> Result {
        guard CGPreflightScreenCaptureAccess() else { return Result("Allow Screen Recording to capture a region.", ok: false) }
        let directory = Self.screenshotDirectory
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        } catch { return Result("I couldn’t create the local screenshots folder.", ok: false) }
        let file = directory.appending(path: "Screenshot-\(UUID().uuidString).png")
        _ = await Self.process("/usr/sbin/screencapture", ["-i", "-x", file.path])
        return FileManager.default.fileExists(atPath: file.path) ? Result("Saved a local screenshot.") :
            Result("The region capture was canceled or unavailable.", ok: false)
    }

    static var privateData: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "Kidrah", directoryHint: .isDirectory)
    }

    static func personalFile(_ name: String) -> URL {
        let destination = privateData.appending(path: name)
        let previous = KidrahWorkspace.root.appending(path: name)
        do {
            try FileManager.default.createDirectory(at: privateData, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            if !FileManager.default.fileExists(atPath: destination.path),
               FileManager.default.isReadableFile(atPath: previous.path) {
                try Data(contentsOf: previous).write(to: destination, options: .withoutOverwriting)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
            }
        } catch {
            // Leave the previous copy intact if migration fails.
        }
        return destination
    }

    private static var screenshotDirectory: URL { privateData.appending(path: "Screenshots", directoryHint: .isDirectory) }
    private static var musicDirectory: URL { privateData.appending(path: "Music", directoryHint: .isDirectory) }
    static var draftFile: URL { privateData.appending(path: "Draft.txt") }

    static func writePrivateDraft(_ text: String) throws {
        try FileManager.default.createDirectory(at: privateData, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try Data(text.utf8).write(to: draftFile, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: draftFile.path)
    }

    private func application(named name: String, localOnly: Bool, forgiving: Bool = false) -> URL? {
        let name = name.lowercased().replacingOccurrences(of: #"\s+(?:app|application)$"#, with: "", options: .regularExpression)
        if let id = Self.aliases[name], !localOnly || Self.privateApps.contains(id) {
            return NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
        }
        guard !localOnly else { return nil }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let directories = ["/Applications", "/System/Applications", "/System/Applications/Utilities", home.appending(path: "Applications").path]
        var fileByName: [String: URL] = [:]
        for path in directories {
            let folder = URL(fileURLWithPath: path, isDirectory: true)
            for url in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
                where url.pathExtension.lowercased() == "app" {
                let key = url.deletingPathExtension().lastPathComponent.lowercased()
                if fileByName[key] == nil { fileByName[key] = url }
            }
        }
        if let exact = fileByName[name] { return exact }
        guard forgiving, let near = Self.nearApplication(name, candidates: Array(fileByName.keys)) else { return nil }
        return fileByName[near]
    }

    static func nearApplication(_ name: String, candidates: [String]) -> String? {
        let query = Array(name.lowercased())
        guard (5...80).contains(query.count) else { return nil }
        let maxEdits = query.count >= 10 ? 2 : 1
        func distance(_ value: String) -> Int {
            let target = Array(value.lowercased())
            guard abs(query.count - target.count) <= maxEdits else { return maxEdits + 1 }
            var row = Array(0...target.count)
            for (offset, character) in query.enumerated() {
                var next = [offset + 1]
                for (index, letter) in target.enumerated() {
                    next.append(min(row[index + 1] + 1, next[index] + 1, row[index] + (character == letter ? 0 : 1)))
                }
                row = next
            }
            return row.last ?? maxEdits + 1
        }
        let ranked = candidates.map { (name: $0, distance: distance($0)) }
            .filter { $0.distance <= maxEdits }
            .sorted { $0.distance < $1.distance }
        guard let nearest = ranked.first, ranked.dropFirst().first?.distance != nearest.distance else { return nil }
        return nearest.name
    }

    private func focusedApp(localOnly: Bool) -> NSRunningApplication? {
        guard let app = NSWorkspace.shared.frontmostApplication, let id = app.bundleIdentifier,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              !localOnly || Self.privateApps.contains(id) else { return nil }
        return app
    }

    private static func isTerminal(_ id: String?) -> Bool {
        let value = id?.lowercased() ?? ""
        return ["terminal", "iterm", "ghostty", "warp", "alacritty", "kitty", "wezterm"].contains(where: value.contains)
    }

    private static func postKey(_ key: Int, flags: CGEventFlags, to app: NSRunningApplication?) -> Bool {
        guard AXIsProcessTrusted(), CGPreflightPostEventAccess(),
              !IsSecureEventInputEnabled(),
              let down = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(key), keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(key), keyDown: false) else { return false }
        if let app, NSWorkspace.shared.frontmostApplication?.processIdentifier != app.processIdentifier { return false }
        for event in [down, up] {
            event.flags = flags
            if let app { event.postToPid(app.processIdentifier) }
            else { event.post(tap: .cghidEventTap) }
        }
        return true
    }

    private static func key(for shortcut: DesktopCommand.Shortcut) -> (Int, CGEventFlags) {
        let cmd = CGEventFlags.maskCommand
        switch shortcut {
        case .newWindow: return (kVK_ANSI_N, cmd)
        case .newTab: return (kVK_ANSI_T, cmd)
        case .closeWindow: return (kVK_ANSI_W, [cmd, .maskShift])
        case .closeTab: return (kVK_ANSI_W, cmd)
        case .nextTab: return (kVK_Tab, .maskControl)
        case .previousTab: return (kVK_Tab, [.maskControl, .maskShift])
        case .reload: return (kVK_ANSI_R, cmd)
        case .back: return (kVK_ANSI_LeftBracket, cmd)
        case .forward: return (kVK_ANSI_RightBracket, cmd)
        case .find: return (kVK_ANSI_F, cmd)
        case .selectAll: return (kVK_ANSI_A, cmd)
        case .copy: return (kVK_ANSI_C, cmd)
        case .cut: return (kVK_ANSI_X, cmd)
        case .paste: return (kVK_ANSI_V, cmd)
        case .undo: return (kVK_ANSI_Z, cmd)
        case .redo: return (kVK_ANSI_Z, [cmd, .maskShift])
        case .save: return (kVK_ANSI_S, cmd)
        case .print: return (kVK_ANSI_P, cmd)
        case .zoomIn: return (kVK_ANSI_Equal, cmd)
        case .zoomOut: return (kVK_ANSI_Minus, cmd)
        case .resetZoom: return (kVK_ANSI_0, cmd)
        case .escape: return (kVK_Escape, [])
        case .tab: return (kVK_Tab, [])
        case .enter: return (kVK_Return, [])
        case .minimize: return (kVK_ANSI_M, cmd)
        case .fullscreen: return (kVK_ANSI_F, [cmd, .maskControl])
        case .space: return (kVK_Space, [])
        case .backspace: return (kVK_Delete, [])
        case .deleteForward: return (kVK_ForwardDelete, [])
        case .left: return (kVK_LeftArrow, [])
        case .right: return (kVK_RightArrow, [])
        case .up: return (kVK_UpArrow, [])
        case .down: return (kVK_DownArrow, [])
        case .reopenTab: return (kVK_ANSI_T, [cmd, .maskShift])
        case .hide: return (kVK_ANSI_H, cmd)
        case .addressBar: return (kVK_ANSI_L, cmd)
        case .spotlight: return (kVK_Space, cmd)
        case .switchApp: return (kVK_Tab, cmd)
        case .nextWindow: return (kVK_ANSI_Grave, cmd)
        case .selectLineStart: return (kVK_LeftArrow, [cmd, .maskShift])
        case .selectLineEnd: return (kVK_RightArrow, [cmd, .maskShift])
        case .deleteWord: return (kVK_Delete, .maskAlternate)
        case .deleteLine: return (kVK_Delete, cmd)
        case .bold: return (kVK_ANSI_B, cmd)
        case .italic: return (kVK_ANSI_I, cmd)
        case .emoji: return (kVK_Space, [cmd, .maskControl])
        case .regionScreenshot: return (kVK_ANSI_4, [cmd, .maskShift])
        }
    }

    private static func volume(_ operation: DesktopCommand.Volume) async -> Result {
        let script: String
        switch operation {
        case .up: script = #"set volume output volume ((output volume of (get volume settings)) + 10)"#
        case .down: script = #"set volume output volume ((output volume of (get volume settings)) - 10)"#
        case .mute: script = "set volume with output muted"
        case .unmute: script = "set volume without output muted"
        case .set(let percent): script = "set volume output volume \(percent)"
        }
        return await process("/usr/bin/osascript", ["-e", script]) != nil ? Result("Volume updated.") :
            Result("I couldn’t change the current audio output.", ok: false)
    }

    private static func serviceName(_ player: MusicRequest.Destination?) -> String? {
        switch player {
        case .spotify: "spotify"
        case .appleMusic: "apple music"
        case .youtube: "youtube"
        default: nil
        }
    }

    private func controlPlayback(_ operation: DesktopCommand.Media, service: String? = nil) async -> Result {
        let workspace = NSWorkspace.shared
        let running = Set(workspace.runningApplications.compactMap(\.bundleIdentifier))
        let front = workspace.frontmostApplication?.bundleIdentifier
        let native = ["com.spotify.client": "spotify", "com.apple.Music": "apple music"]
        let currentURL = service == nil || service == "youtube" ? await BrowserAutomation.currentURL() : nil
        let frontYouTube = currentURL.map(BrowserAutomation.isYouTubePlayback) == true
        let remembered = Self.serviceName(songPlayer)
        if service == nil, operation == .resume, let pausedPlayer {
            if pausedPlayer == .local { return playLocalControl(operation) }
            if let player = Self.serviceName(pausedPlayer) {
                let samePage = currentURL == lastYouTubePlayer
                return await controlPlayer(operation, service: player, currentURL: samePage ? currentURL : nil)
            }
        }
        let target = service ?? native[front ?? ""] ?? (frontYouTube ? "youtube" : nil)
        if let target { return await controlPlayer(operation, service: target, currentURL: currentURL) }
        if songPlayer == .local, privateMusic.hasSelection { return playLocalControl(operation) }
        if let remembered {
            let selected = await controlPlayer(operation, service: remembered, currentURL: currentURL)
            if selected.ok || remembered == "youtube" || native.contains(where: { $0.value == remembered && running.contains($0.key) }) {
                return selected
            }
        }
        let available = native.filter { running.contains($0.key) }
        if available.count == 1, let player = available.values.first {
            return await controlPlayer(operation, service: player, currentURL: currentURL)
        }
        if available.count > 1 {
            return await media(operation, service: nil)
        }
        if privateMusic.hasSelection { return playLocalControl(operation) }
        if await BrowserAutomation.focusYouTubePlayback(lastYouTubePlayer) {
            return await controlPlayer(operation, service: "youtube", currentURL: await BrowserAutomation.currentURL())
        }
        return playLocalControl(operation)
    }

    private func controlPlayer(_ operation: DesktopCommand.Media, service: String, currentURL: URL?) async -> Result {
        if service != "youtube" {
            let result = await media(operation, service: service)
            if result.ok {
                songPlayer = service == "spotify" ? .spotify : .appleMusic
                pausedPlayer = operation == .pause ? songPlayer : nil
            }
            return result
        }
        var page = currentURL
        if page.map(BrowserAutomation.isYouTubePlayback) != true,
           await BrowserAutomation.focusYouTubePlayback(lastYouTubePlayer) {
            page = await BrowserAutomation.currentURL()
        }
        guard let page, BrowserAutomation.isYouTubePlayback(page), let host = page.host else {
            return Result("I couldn’t find an open YouTube player. Bring the song’s tab forward and try again.", ok: false)
        }
        let pause = operation == .pause
        let action = pause ? "media.pause()" : "media.play().catch(() => {})"
        let script = """
        (() => {
            if (location.hostname !== \(Self.appleString(host))) return '';
            const key = new URL(location.href).searchParams.get('v');
            const expected = new URL(\(Self.appleString(page.absoluteString))).searchParams.get('v');
            if (expected && key !== expected) return '';
            const items = [...document.querySelectorAll('video,audio')].filter(v => v.readyState > 0 && !v.ended);
            const media = document.querySelector('#movie_player video.html5-main-video, ytmusic-player video')
                || items.find(v => !v.paused) || (items.length === 1 ? items[0] : null);
            if (!media || media.readyState === 0) return '';
            \(action);
            return media.paused ? 'paused' : 'playing';
        })()
        """
        let expected = pause ? "paused" : "playing"
        let before = await BrowserAutomation.runPageScript(script)
        var changed = before == expected
        if before == "paused" && !pause {
            // play() can settle asynchronously and may need a native button press.
            try? await Task.sleep(for: .milliseconds(180))
            changed = await BrowserAutomation.runPageScript(script) == expected
        }
        if !changed {
            changed = await pressYouTubePlayback(pause: pause, on: page)
        }
        guard changed else {
            return Result("I couldn’t verify YouTube playback. Allow Kidrah to control your browser in macOS Automation or Accessibility settings.", ok: false)
        }
        songPlayer = .youtube
        pausedPlayer = pause ? .youtube : nil
        lastYouTubePlayer = page
        return Result(pause ? "Paused YouTube." : "Resumed YouTube.")
    }

    private func pressYouTubePlayback(pause: Bool, on page: URL) async -> Bool {
        guard let id = NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
              let browser = await AppAccessibility.activate(id),
              await BrowserAutomation.currentURL() == page else { return false }
        func button(named label: String) -> AXUIElement? {
            guard let window = browser.window else { return nil }
            let matches = AppAccessibility.nodes(in: window).filter {
                AppAccessibility.value($0, kAXRoleAttribute) as? String == kAXButtonRole &&
                AppAccessibility.labels($0).contains { value in
                    [label, label + " (k)"].contains(value.lowercased())
                } && AppAccessibility.supportsPress($0)
            }
            return matches.count == 1 ? matches.first : nil
        }
        let desired = pause ? "play" : "pause"
        if button(named: desired) != nil { return true }
        guard let hit = button(named: pause ? "pause" : "play"), browser.press(hit) else { return false }
        return await browser.wait { button(named: desired) != nil }
    }

    private func media(_ operation: DesktopCommand.Media, service: String?) async -> Result {
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        if service == nil || service == "youtube",
           let current = await BrowserAutomation.currentURL(), let host = current.host,
           service != "youtube" || BrowserAutomation.host(host, matches: "youtube.com") {
            let command: String
            switch operation {
            case .pause: command = "m.pause(); return 'paused';"
            case .resume: command = "m.play().catch(() => {}); return 'requested';"
            case .toggle: command = "if (m.paused) { m.play().catch(() => {}); return 'requested'; } m.pause(); return 'paused';"
            case .next, .previous:
                let target = operation == .next ? ".ytp-next-button" : ".ytp-prev-button"
                command = """
                if (!['www.youtube.com', 'youtube.com', 'm.youtube.com'].includes(location.hostname)) return '';
                const button = document.querySelector('\(target)');
                if (!button || button.getAttribute('aria-disabled') === 'true' || !button.getClientRects().length) return '';
                button.click(); return 'requested';
                """
            }
            let script = """
            (() => {
                if (location.hostname !== \(Self.appleString(host))) return '';
                const elements = [...document.querySelectorAll('video,audio')].filter((node) => node.readyState > 0);
                let m = elements.find((node) => !node.paused);
                if (!m && elements.length === 1) m = elements[0];
                if (!m) return '';
                \(command)
            })()
            """
            if let result = await BrowserAutomation.runPageScript(script), ["paused", "requested"].contains(result) {
                return Result(result == "paused" ? "Paused browser playback." : "Sent the playback command to the active tab.")
            }
            if service == "youtube" || BrowserAutomation.host(host, matches: "youtube.com") {
                return Result("I couldn’t control the active YouTube player.", ok: false)
            }
        }
        if service == "youtube" { return Result("Bring the YouTube tab forward first.", ok: false) }
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let spotifyID = "com.spotify.client"
        let musicID = "com.apple.Music"
        let id: String
        if service == "spotify" {
            id = spotifyID
        } else if service == "music" || service == "apple music" {
            id = musicID
        } else if let front, [spotifyID, musicID].contains(front) {
            id = front
        } else {
            let candidates = [spotifyID, musicID].filter { running.contains($0) }
            guard !candidates.isEmpty else { return Result("Open a media player first.", ok: false) }
            if candidates.count == 1 {
                id = candidates[0]
            } else {
                let first = await NativeAutomation.run("tell application id \(NativeAutomation.string(spotifyID)) to return player state as text")
                let second = await NativeAutomation.run("tell application id \(NativeAutomation.string(musicID)) to return player state as text")
                guard let first, let second, (first == "playing") != (second == "playing") else {
                    return Result("Name Spotify or Music so I can choose the player.", ok: false)
                }
                id = first == "playing" ? spotifyID : musicID
            }
        }
        let appName = id == spotifyID ? "Spotify" : "Music"
        guard running.contains(id) else { return Result("Open \(appName) first.", ok: false) }
        let action: String
        switch operation {
        case .pause: action = "pause"
        case .resume: action = "play"
        case .toggle: action = "playpause"
        case .next: action = "next track"
        case .previous: action = "previous track"
        }
        let player = NativeAutomation.string(id)
        let script = """
        with timeout of 3 seconds
            tell application id \(player)
                \(action)
                return player state as text
            end tell
        end timeout
        """
        guard let state = await NativeAutomation.run(script) else {
            return Result("I couldn’t change playback in \(appName). Check Automation access and the track name.", ok: false)
        }
        if operation == .pause && state == "playing" || operation == .resume && state != "playing" {
            return Result("\(appName) is still \(state).", ok: false)
        }
        if service == nil {
            songPlayer = id == spotifyID ? .spotify : .appleMusic
            if operation == .pause || operation == .resume {
                pausedPlayer = operation == .pause ? songPlayer : nil
            }
        }
        if ["playing", "paused", "stopped"].contains(state) {
            return Result("\(appName) is \(state).")
        }
        return Result("Sent the playback command to \(appName).")
    }

    private static func appleString(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            .components(separatedBy: .newlines).joined(separator: " ") + "\""
    }

    private static func process(_ command: String, _ arguments: [String]) async -> String? {
        await Task.detached(priority: .userInitiated) {
            let task = Process()
            let output = Pipe()
            task.executableURL = URL(fileURLWithPath: command)
            task.arguments = arguments
            task.standardOutput = output
            task.standardError = FileHandle.nullDevice
            do { try task.run() } catch { return nil }
            let data = output.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            guard task.terminationStatus == 0 else { return nil }
            return String(decoding: data, as: UTF8.self)
        }.value
    }

    private func pressControl(named name: String, ordinal: Int?) -> Result {
        guard AXIsProcessTrusted(), !IsSecureEventInputEnabled(), let app = focusedApp(localOnly: false),
              !Self.isTerminal(app.bundleIdentifier),
              let window = Self.element(AXUIElementCreateApplication(app.processIdentifier), kAXFocusedWindowAttribute) else {
            return Result("Bring the app or browser window forward and allow Accessibility access.", ok: false)
        }
        let blocked = #"(?i)\b(?:buy|purchase|pay|send|submit|delete|remove|install|confirm|post|publish|share|order|subscribe|checkout|transfer)\b"#
        let roles = [kAXButtonRole, "AXLink", kAXRadioButtonRole, kAXCheckBoxRole]
        var nodes = [window]
        var hits: [(node: AXUIElement, frame: CGRect)] = []
        var index = 0
        let viewport = Self.frame(window) ?? .null
        while index < nodes.count && index < 1600 {
            let node = nodes[index]
            index += 1
            if let children = Self.attribute(node, kAXChildrenAttribute) as? [AXUIElement] {
                nodes.append(contentsOf: children.prefix(max(0, 1600 - nodes.count)))
            }
            guard let role = Self.attribute(node, kAXRoleAttribute) as? String, roles.contains(role),
                  (Self.attribute(node, kAXEnabledAttribute) as? Bool) != false,
                  let frame = Self.frame(node), viewport.intersects(frame) else { continue }
            let labels = [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute, kAXValueAttribute]
                .compactMap { Self.attribute(node, $0) as? String }
                .filter { !$0.isEmpty }
            guard !labels.isEmpty, !labels.contains(where: { $0.range(of: blocked, options: .regularExpression) != nil }) else { continue }
            if ordinal == nil {
                guard labels.contains(where: { $0.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }) else { continue }
            } else {
                guard role == "AXLink", let url = Self.attribute(node, kAXURLAttribute) as? URL,
                      ["http", "https"].contains(url.scheme ?? "") else { continue }
                if name == "video" || name == "short" {
                    guard ["www.youtube.com", "youtube.com", "m.youtube.com"].contains(url.host ?? ""),
                          name == "short" ? url.path.hasPrefix("/shorts/") : url.path == "/watch" else { continue }
                }
                guard !hits.contains(where: { $0.frame.intersects(frame) }) else { continue }
            }
            hits.append((node, frame))
        }
        if let ordinal {
            hits.sort {
                let a = (row: Int($0.frame.midY / 32), column: $0.frame.minX, y: $0.frame.minY)
                let b = (row: Int($1.frame.midY / 32), column: $1.frame.minX, y: $1.frame.minY)
                return a < b
            }
            let index = ordinal == -1 ? hits.count - 1 : ordinal - 1
            guard hits.indices.contains(index) else { return Result("I couldn’t find that visible \(name).", ok: false) }
            hits = [hits[index]]
        }
        guard hits.count == 1, let hit = hits.first else {
            return Result(hits.isEmpty ? "I couldn’t find a visible control named \(name)." :
                "More than one control is named \(name).", ok: false)
        }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier,
              AXUIElementPerformAction(hit.node, kAXPressAction as CFString) == .success else {
            return Result("That control didn’t accept the click.", ok: false)
        }
        return Result("Opened the \(name).")
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var result: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success ? result : nil
    }

    private static func element(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        guard let result = attribute(element, name), CFGetTypeID(result) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(result, to: AXUIElement.self)
    }

    private static func frame(_ element: AXUIElement) -> CGRect? {
        guard let pos = attribute(element, kAXPositionAttribute), CFGetTypeID(pos) == AXValueGetTypeID(),
              let dims = attribute(element, kAXSizeAttribute), CFGetTypeID(dims) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(unsafeDowncast(pos, to: AXValue.self), .cgPoint, &point),
              AXValueGetValue(unsafeDowncast(dims, to: AXValue.self), .cgSize, &size),
              size.width.isFinite, size.height.isFinite, point.x.isFinite, point.y.isFinite,
              size.width > 0, size.height > 0 else { return nil }
        return CGRect(origin: point, size: size)
    }
}
