import AppKit
import ApplicationServices

@MainActor
enum BrowserAutomation {
    private struct Browser {
        let bundle: String
        let name: String
        let dialect: String
    }

    private static let browsers = [
        Browser(bundle: "com.google.Chrome", name: "Chrome", dialect: "chromium"),
        Browser(bundle: "company.thebrowser.Browser", name: "Arc", dialect: "arc"),
        Browser(bundle: "com.apple.Safari", name: "Safari", dialect: "safari"),
        Browser(bundle: "com.brave.Browser", name: "Brave", dialect: "chromium"),
        Browser(bundle: "com.microsoft.edgemac", name: "Edge", dialect: "chromium"),
        Browser(bundle: "com.vivaldi.Vivaldi", name: "Vivaldi", dialect: "chromium")
    ]

    private static var running: [Browser] {
        let workspace = NSWorkspace.shared
        let active = workspace.frontmostApplication?.bundleIdentifier
        let apps = Set(workspace.runningApplications.compactMap(\.bundleIdentifier))
        return browsers.filter { apps.contains($0.bundle) }
            .sorted { lhs, rhs in (lhs.bundle == active ? 0 : 1) < (rhs.bundle == active ? 0 : 1) }
    }

    static func currentURL() async -> URL? {
        guard let browser = running.first,
              browser.bundle == NSWorkspace.shared.frontmostApplication?.bundleIdentifier else { return nil }
        let window = browser.dialect == "safari" ? "current tab" : "active tab"
        let source = """
        with timeout of 3 seconds
            tell application id "\(browser.bundle)" to return URL of \(window) of front window
        end timeout
        """
        if let address = await NativeAutomation.run(source), let url = URL(string: address), url.scheme != nil {
            return url
        }
        // Accessibility can identify the front document when browser Apple Events are unavailable.
        guard AXIsProcessTrusted(), let app = NSWorkspace.shared.frontmostApplication,
              app.bundleIdentifier == browser.bundle else { return nil }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.25)
        guard let value = AppAccessibility.value(root, kAXFocusedWindowAttribute),
              CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let focusedWindow = unsafeDowncast(value, to: AXUIElement.self)
        for node in AppAccessibility.nodes(in: focusedWindow)
            where AppAccessibility.value(node, kAXRoleAttribute) as? String == "AXWebArea" {
            if let url = AppAccessibility.value(node, kAXURLAttribute) as? URL { return url }
        }
        return nil
    }

    static func runPageScript(_ javascript: String) async -> String? {
        guard let browser = running.first,
              browser.bundle == NSWorkspace.shared.frontmostApplication?.bundleIdentifier else { return nil }
        let source: String
        let quoted = NativeAutomation.string(javascript)
        switch browser.dialect {
        case "safari": source = "do JavaScript \(quoted) in current tab of front window"
        case "arc": source = "tell active tab of front window to execute javascript \(quoted)"
        default: source = "execute active tab of front window javascript \(quoted)"
        }
        let result = await NativeAutomation.run("""
        with timeout of 2 seconds
            tell application id "\(browser.bundle)" to \(source)
        end timeout
        """)
        if let result, let decoded = try? JSONDecoder().decode(String.self, from: Data(result.utf8)) { return decoded }
        return result
    }

    static func navigate(_ url: URL, chromeOnly: Bool, reuseSite: Bool = false) async -> Bool {
        let candidates = chromeOnly ? running.filter { $0.bundle == "com.google.Chrome" } : running
        for browser in candidates {
            if await tabOperation(.focusExact, url: url, in: browser) { return true }
        }
        if reuseSite, let front = candidates.first,
           front.bundle == NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
           let current = await currentURL(), let currentHost = current.host, let nextHost = url.host,
           host(currentHost, matches: nextHost) {
            let tab = front.dialect == "safari" ? "current tab" : "active tab"
            let source = """
            with timeout of 3 seconds
                tell application id "\(front.bundle)"
                    if (URL of \(tab) of front window) is not \(NativeAutomation.string(current.absoluteString)) then return "changed"
                    set URL of \(tab) of front window to \(NativeAutomation.string(url.absoluteString))
                    return "done"
                end tell
            end timeout
            """
            if await NativeAutomation.run(source) == "done" { return true }
        }
        let selected = candidates.first ?? (chromeOnly ? browsers.first : nil)
        if let selected {
            guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: selected.bundle) else { return false }
            return (try? await NSWorkspace.shared.open([url], withApplicationAt: app, configuration: .init())) != nil
        }
        return NSWorkspace.shared.open(url)
    }

    static func isYouTubePlayback(_ url: URL) -> Bool {
        guard ["youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com"].contains(url.host ?? ""),
              url.scheme == "https" else { return false }
        return url.path == "/watch" || url.path.hasPrefix("/shorts/") || url.host == "music.youtube.com"
    }

    static func focusYouTubePlayback(_ preferred: URL?) async -> Bool {
        if let preferred {
            for browser in running {
                if await tabOperation(.focusExact, url: preferred, in: browser) { return true }
            }
        }
        var matches: [TabReference] = []
        for browser in running {
            for host in ["www.youtube.com", "m.youtube.com", "music.youtube.com"] {
                let site = URL(string: "https://" + host)!
                let items = await matchingTabs(.focusHost, url: site, in: browser) ?? []
                matches += items.filter { URL(string: $0.address).map(isYouTubePlayback) == true }
                if matches.count > 1 { return false }
            }
        }
        guard let match = matches.first else { return false }
        return await act(.focusHost, on: match)
    }

    static func performNamedTab(close: Bool, url: URL) async -> Bool {
        let operation: TabOperation = close ? .closeHost : .focusHost
        if close {
            var candidate: TabReference?
            for browser in running {
                guard let matches = await matchingTabs(operation, url: url, in: browser), matches.count < 2 else { return false }
                if let found = matches.first {
                    guard candidate == nil else { return false }
                    candidate = found
                }
            }
            guard let candidate else { return false }
            return await act(operation, on: candidate)
        }
        for browser in running {
            if await tabOperation(operation, url: url, in: browser) { return true }
        }
        return false
    }

    enum TabOperation { case focusExact, focusHost, closeHost }

    private struct TabReference {
        let browser: Browser
        let offset: Int
        let address: String
    }

    static func host(_ actual: String, matches expected: String) -> Bool {
        func canonical(_ value: String) -> String {
            var value = value.lowercased()
            if value.hasPrefix("www.") { value.removeFirst(4) }
            return value
        }
        return canonical(actual) == canonical(expected)
    }

    private static func tabOperation(_ operation: TabOperation, url: URL, in browser: Browser) async -> Bool {
        guard let match = await matchingTabs(operation, url: url, in: browser)?.first else { return false }
        return await act(operation, on: match)
    }

    private static func matchingTabs(_ operation: TabOperation, url: URL, in browser: Browser) async -> [TabReference]? {
        guard let host = url.host, ["http", "https"].contains(url.scheme ?? "") else { return [] }
        let scope = browser.dialect == "arc" ? "active space of front window" : "front window"
        let tabList = """
        with timeout of 2 seconds
            tell application id "\(browser.bundle)"
                if (count of windows) is 0 then return ""
                set urls to URL of every tab of \(scope)
                set AppleScript's text item delimiters to linefeed
                return urls as text
            end tell
        end timeout
        """
        guard let urls = await NativeAutomation.run(tabList) else { return nil }
        return urls.components(separatedBy: .newlines).enumerated().compactMap { offset, address in
            guard let found = URL(string: address), let foundHost = found.host,
                  Self.host(foundHost, matches: host) else { return nil }
            if operation == .focusExact {
                guard (found.path.isEmpty ? "/" : found.path) == (url.path.isEmpty ? "/" : url.path),
                      found.query == url.query, found.fragment == url.fragment else { return nil }
            }
            return TabReference(browser: browser, offset: offset, address: address)
        }
    }

    private static func act(_ operation: TabOperation, on reference: TabReference) async -> Bool {
        let browser = reference.browser
        let offset = reference.offset
        let tab = "tab \(offset + 1) of " + (browser.dialect == "arc" ? "active space of front window" : "front window")
        let action: String
        if operation == .closeHost {
            action = "close referencedTab"
        } else {
            switch browser.dialect {
            case "safari": action = "set current tab of front window to referencedTab"
            case "arc": action = "select referencedTab"
            default: action = "set active tab index of front window to \(offset + 1)"
            }
        }
        let run = """
        with timeout of 2 seconds
            tell application id "\(browser.bundle)"
                set referencedTab to \(tab)
                if (URL of referencedTab) is not \(NativeAutomation.string(reference.address)) then return "changed"
                \(action)
                activate
                return "done"
            end tell
        end timeout
        """
        return await NativeAutomation.run(run) == "done"
    }
}
