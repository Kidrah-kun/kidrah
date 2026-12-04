import Foundation

struct SpotifyQuery: Equatable {
    enum Kind: String { case track, album, artist, playlist }
    let title: String
    let artist: String?
    let kind: Kind

    static func parse(_ input: String) -> Self? {
        let source = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let prefix = source.range(of: #"(?i)^play\s+"#, options: .regularExpression),
              let suffix = source.range(of: #"(?i)\s+on spotify[.!?]?$"#, options: .regularExpression),
              prefix.upperBound <= suffix.lowerBound else { return nil }
        var title = String(source[prefix.upperBound..<suffix.lowerBound])
        var kind: Kind = .track
        for candidate in [Kind.album, .artist, .playlist, .track] {
            let suffix = " " + candidate.rawValue
            if title.lowercased().hasSuffix(suffix) {
                title.removeLast(suffix.count)
                kind = candidate
                break
            }
            let prefix = candidate.rawValue + " "
            if title.lowercased().hasPrefix(prefix) {
                title.removeFirst(prefix.count)
                kind = candidate
                break
            }
        }
        var artist: String?
        if kind == .track || kind == .album, let by = title.range(of: " by ", options: [.caseInsensitive, .backwards]) {
            artist = String(title[by.upperBound...])
            title = String(title[..<by.lowerBound])
        }
        let quotes = CharacterSet(charactersIn: "\"“”").union(.whitespacesAndNewlines)
        title = title.trimmingCharacters(in: quotes)
        artist = artist?.trimmingCharacters(in: quotes)
        guard !title.isEmpty, title.count <= 160, artist?.isEmpty != true else { return nil }
        return Self(title: title, artist: artist, kind: kind)
    }
}

struct MusicRequest: Equatable {
    enum Destination: String { case automatic, local, spotify, appleMusic, youtube }
    let title: String
    let artist: String?
    let destination: Destination

    var searchTerms: String { [title, artist].compactMap { $0 }.joined(separator: " ") }
    var track: SpotifyQuery { .init(title: title, artist: artist, kind: .track) }

    static func parse(_ text: String) -> Self? {
        let pattern = #"(?i)^(?:play|put on)\s+(.+?)(?:\s+(?:on|in|from)\s+(spotify|apple music|music|youtube(?: music)?|kidrah music|my local music))?[.!?]?$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let titleRange = Range(match.range(at: 1), in: text) else { return nil }
        let service = Range(match.range(at: 2), in: text).map { text[$0].lowercased() }
        let destination: Destination = switch service {
        case "spotify": .spotify
        case "apple music", "music": .appleMusic
        case "youtube", "youtube music": .youtube
        case "kidrah music", "my local music": .local
        default: .automatic
        }
        let value = String(text[titleRange]).replacingOccurrences(of: #"(?i)^(?:the\s+song|the\s+track|song|track)\s+"#,
                                                                 with: "", options: .regularExpression)
        let quoted = value.hasPrefix("\"") && value.hasSuffix("\"") || value.hasPrefix("“") && value.hasSuffix("”")
        let by = quoted ? nil : value.range(of: " by ", options: [.caseInsensitive, .backwards])
        let trim = CharacterSet(charactersIn: "\"“”").union(.whitespacesAndNewlines)
        let title = (by.map { String(value[..<$0.lowerBound]) } ?? value).trimmingCharacters(in: trim)
        let artist = by.map { String(value[$0.upperBound...]).trimmingCharacters(in: trim) }
        guard !title.isEmpty, title.count <= 160, artist?.isEmpty != true, (artist?.count ?? 0) <= 120 else { return nil }
        return Self(title: title, artist: artist, destination: destination)
    }

    static func normalized(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .init(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: #"[^\p{L}\p{N}]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }
}

actor SpotifyCatalog {
    enum Lookup { case found(String), noExactMatch, ambiguous, needsCredentials, unavailable }
    private struct Credentials: Decodable, Equatable { let clientID: String; let clientSecret: String }
    private struct Token: Decodable {
        let access_token: String
        let expires_in: Int
    }
    struct Item: Decodable {
        struct Artist: Decodable { let name: String }
        let name: String?
        let uri: String?
        let artists: [Artist]?
    }
    private struct SearchResult: Decodable {
        struct Results: Decodable { let items: [Item?] }
        let tracks: Results?
        let artists: Results?
        let albums: Results?
        let playlists: Results?
        func items(_ kind: SpotifyQuery.Kind) -> [Item] {
            let matching: Results?
            switch kind {
            case .track: matching = tracks
            case .artist: matching = artists
            case .album: matching = albums
            case .playlist: matching = playlists
            }
            return matching?.items.compactMap { $0 } ?? []
        }
    }
    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
    private let credentialsFile: URL
    private let session: URLSession
    private var token: (value: String, expires: Date, credentials: Credentials)?

    init(credentialsFile: URL) {
        self.credentialsFile = credentialsFile
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 7
        config.httpShouldSetCookies = false
        config.urlCache = nil
        session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }

    func lookup(_ query: SpotifyQuery) async -> Lookup {
        guard let credentials = readCredentials() else { return .needsCredentials }
        do {
            let token = try await accessToken(using: credentials)
            var url = URLComponents(string: "https://api.spotify.com/v1/search")!
            let text = [query.title, query.artist].compactMap { $0 }.joined(separator: " ")
            url.queryItems = [URLQueryItem(name: "q", value: text),
                              URLQueryItem(name: "type", value: query.kind.rawValue),
                              URLQueryItem(name: "limit", value: "10")]
            guard let endpoint = url.url else { return .unavailable }
            var request = URLRequest(url: endpoint)
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
            let data = try await requestData(request)
            let results = try JSONDecoder().decode(SearchResult.self, from: data)
            return Self.select(results.items(query.kind), for: query)
        } catch {
            token = nil
            return .unavailable
        }
    }

    static func select(_ items: [Item], for query: SpotifyQuery) -> Lookup {
        var matches: Set<String> = []
        for item in items {
            guard let name = item.name, let uri = item.uri,
                  name.compare(query.title, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame,
                  validURI(uri, kind: query.kind) else { continue }
            if let artist = query.artist,
               item.artists?.contains(where: { $0.name.compare(artist, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }) != true {
                continue
            }
            matches.insert(uri)
        }
        if matches.count > 1 { return .ambiguous }
        return matches.first.map(Lookup.found) ?? .noExactMatch
    }

    static func validURI(_ uri: String, kind: SpotifyQuery.Kind) -> Bool {
        uri.range(of: "^spotify:\(kind.rawValue):[a-zA-Z0-9]{22}$", options: .regularExpression) != nil
    }

    private func readCredentials() -> Credentials? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: credentialsFile.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
              let permissions = attributes[.posixPermissions] as? NSNumber, permissions.intValue & 0o077 == 0,
              (attributes[.size] as? NSNumber)?.intValue ?? 0 < 4_096,
              let content = try? Data(contentsOf: credentialsFile),
              let credentials = try? JSONDecoder().decode(Credentials.self, from: content),
              !credentials.clientID.isEmpty, !credentials.clientSecret.isEmpty else { return nil }
        return credentials
    }

    private func accessToken(using credentials: Credentials) async throws -> String {
        if let token, token.expires > .now, token.credentials == credentials { return token.value }
        var request = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!)
        request.httpMethod = "POST"
        let authorization = Data((credentials.clientID + ":" + credentials.clientSecret).utf8).base64EncodedString()
        request.setValue("Basic " + authorization, forHTTPHeaderField: "Authorization")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("grant_type=client_credentials".utf8)
        let data = try await requestData(request)
        let result = try JSONDecoder().decode(Token.self, from: data)
        token = (result.access_token, .now.addingTimeInterval(Double(max(0, result.expires_in - 30))), credentials)
        return result.access_token
    }

    private func requestData(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode, (200...299).contains(status) else {
            throw URLError(.badServerResponse)
        }
        return data
    }
}
