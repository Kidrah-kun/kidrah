import AppKit
import SQLite3

enum PersonalDestination: Equatable {
    case notion(String, database: Bool)
    case arc(String)

    static func parse(_ text: String) -> Self? {
        let pattern = #"(?i)^(?:open|switch to)\s+(?:the\s+)?(?:notion (page|database)\s+(.+?)|notion (.+?)\s+(page|database)|arc space\s+(.+?)|(.+?)\s+(?:arc space|space in arc))[.!?]?$"#
        let regex = try! NSRegularExpression(pattern: pattern)
        guard let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        func field(_ index: Int) -> String? {
            Range(match.range(at: index), in: text).map { String(text[$0]).trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        if let name = field(2) ?? field(3), let kind = field(1) ?? field(4) {
            return .notion(name, database: kind.lowercased() == "database")
        }
        return (field(5) ?? field(6)).map(Self.arc)
    }

    @MainActor
    func open() async -> Bool {
        switch self {
        case .arc(let name):
            let bundle = "company.thebrowser.Browser"
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle),
                  (try? await NSWorkspace.shared.openApplication(at: url, configuration: .init())) != nil else { return false }
            let query = """
            with timeout of 5 seconds
                tell application id "\(bundle)"
                    set matches to (every space of front window whose title is \(NativeAutomation.string(name)))
                    if (count of matches) is not 1 then return "unresolved"
                    tell front window to focus (item 1 of matches)
                    activate
                    return "done"
                end tell
            end timeout
            """
            return await NativeAutomation.run(query) == "done"
        case .notion(let name, let database):
            let home = FileManager.default.homeDirectoryForCurrentUser
            let file = home.appending(path: "Library/Application Support/Notion/notion.db")
            guard let address = await Task.detached(priority: .userInitiated, operation: {
                Self.notionURL(name: name, database: database, file: file)
            }).value, let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "notion.id") else { return false }
            return (try? await NSWorkspace.shared.open([address], withApplicationAt: app, configuration: .init())) != nil
        }
    }

    static func notionURL(name: String, database: Bool, file: URL) -> URL? {
        var connection: OpaquePointer?
        let status = sqlite3_open_v2(file.path, &connection, SQLITE_OPEN_READONLY | SQLITE_OPEN_PRIVATECACHE, nil)
        defer { sqlite3_close(connection) }
        guard status == SQLITE_OK else { return nil }
        sqlite3_busy_timeout(connection, 350)
        var statement: OpaquePointer?
        let type = database ? "collection_view_page" : "page"
        guard sqlite3_prepare_v2(connection,
              "SELECT id, properties FROM block WHERE type = '\(type)' AND properties IS NOT NULL LIMIT 12000",
              -1, &statement, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(statement) }
        var matches: Set<String> = []
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let id = sqlite3_column_text(statement, 0), let raw = sqlite3_column_text(statement, 1),
                  let uuid = UUID(uuidString: String(cString: id)),
                  let properties = (try? JSONSerialization.jsonObject(with: Data(String(cString: raw).utf8))) as? [String: Any],
                  let segments = properties["title"] as? [[Any]] else { continue }
            let title = segments.compactMap { $0.first as? String }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
            if title.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame {
                matches.insert(uuid.uuidString.replacingOccurrences(of: "-", with: "").lowercased())
                if matches.count > 1 { return nil }
            }
        }
        return matches.first.flatMap { URL(string: "notion://www.notion.so/" + $0) }
    }
}
