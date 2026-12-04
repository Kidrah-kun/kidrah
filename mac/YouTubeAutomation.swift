import Foundation

enum YouTubeCommand: Equatable {
    case channel(String)
    case section(String)

    static func parse(_ text: String) -> Self? {
        let key = text.lowercased().trimmingCharacters(in: .punctuationCharacters)
        switch key {
        case "go to shorts", "open the shorts tab": return .section("shorts")
        case "go to videos", "open the videos tab": return .section("videos")
        case "go to playlists", "open the playlists tab": return .section("playlists")
        default: break
        }
        let pattern = #"(?i)^(?:open|go to|find)\s+(?:the\s+)?(?:youtube channel\s+(.+?)|(.+?)\s+(?:on youtube|youtube channel)|(.+?)\s+channel on youtube)[.!?]?$"#
        let regex = try! NSRegularExpression(pattern: pattern)
        guard !key.hasPrefix("find "), let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        let values = (1..<match.numberOfRanges).compactMap { Range(match.range(at: $0), in: text).map { String(text[$0]) } }
        guard let name = values.first, !name.isEmpty, name.count <= 120 else { return nil }
        return .channel(name)
    }

    static func channelSection(_ url: URL, section: String) -> URL? {
        guard let host = url.host, ["youtube.com", "www.youtube.com", "m.youtube.com"].contains(host),
              ["shorts", "videos", "playlists"].contains(section) else { return nil }
        let pieces = url.path.split(separator: "/")
        guard let prefix = pieces.first else { return nil }
        let path: String
        if prefix.hasPrefix("@") && prefix.count > 1 {
            path = "/" + prefix
        } else if ["channel", "c", "user"].contains(prefix), pieces.count >= 2 {
            path = "/" + prefix + "/" + pieces[1]
        } else { return nil }
        var components = URLComponents()
        components.scheme = "https"
        components.host = "www.youtube.com"
        components.path = path + "/" + section
        return components.url
    }
}

@MainActor
enum YouTubeAutomation {
    static func run(_ command: YouTubeCommand) async -> String? {
        switch command {
        case .section(let section):
            guard let current = await BrowserAutomation.currentURL(),
                  let url = YouTubeCommand.channelSection(current, section: section),
                  await BrowserAutomation.navigate(url, chromeOnly: false, reuseSite: true) else { return nil }
            return "Opened the channel’s \(section)."
        case .channel(let name):
            var components = URLComponents(string: "https://www.youtube.com/results")!
            components.queryItems = [URLQueryItem(name: "search_query", value: name),
                                     URLQueryItem(name: "sp", value: "EgIQAg==")]
            guard let url = components.url, await BrowserAutomation.navigate(url, chromeOnly: false, reuseSite: true),
                  let literal = try? JSONEncoder().encode(name) else { return nil }
            let script = """
            (() => {
                if (!['www.youtube.com', 'youtube.com', 'm.youtube.com'].includes(location.hostname) ||
                    location.pathname !== '/results' ||
                    new URL(location.href).searchParams.get('search_query') !== \(String(decoding: literal, as: UTF8.self))) return '';
                const name = new URL(location.href).searchParams.get('search_query').trim().toLowerCase();
                const matches = new Set();
                for (const item of document.querySelectorAll('ytd-channel-renderer')) {
                    const title = item.querySelector('#channel-title, #text-container');
                    const link = item.querySelector('a#main-link[href]');
                    if (title?.innerText.trim().toLowerCase() !== name || !link) continue;
                    const result = new URL(link.href, location.origin);
                    if (result.origin === location.origin) matches.add(result.href);
                }
                return matches.size === 1 ? [...matches][0] : '';
            })()
            """
            for _ in 0..<4 {
                if Task.isCancelled { return nil }
                if let result = await BrowserAutomation.runPageScript(script), let candidate = URL(string: result),
                   let videos = YouTubeCommand.channelSection(candidate, section: "videos"),
                   await BrowserAutomation.navigate(videos, chromeOnly: false, reuseSite: true) {
                    return "Opened the videos for \(name)."
                }
                try? await Task.sleep(for: .milliseconds(200))
            }
            return "Opened YouTube’s channel results for \(name). I couldn’t verify a unique exact channel from the page."
        }
    }
}

enum YouTubeSongSearch {
    struct Video: Equatable {
        let id: String
        let title: String
        let channel: String

        var watchURL: URL? {
            guard id.range(of: #"^[A-Za-z0-9_-]{11}$"#, options: .regularExpression) != nil else { return nil }
            var url = URLComponents(string: "https://www.youtube.com/watch")!
            url.queryItems = [URLQueryItem(name: "v", value: id)]
            return url.url
        }
    }

    static func searchURL(_ request: MusicRequest) -> URL {
        var url = URLComponents(string: "https://www.youtube.com/results")!
        url.queryItems = [URLQueryItem(name: "search_query", value: request.searchTerms)]
        return url.url!
    }

    static func lookup(_ request: MusicRequest) async -> Video? {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 3
        configuration.timeoutIntervalForResource = 4
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var urlRequest = URLRequest(url: searchURL(request))
        urlRequest.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        urlRequest.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 Chrome/131.0.0.0 Safari/537.36",
                            forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await session.data(for: urlRequest),
              (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 8_000_000,
              let html = String(data: data, encoding: .utf8) else { return nil }
        return select(parse(html), for: request)
    }

    static func parse(_ html: String) -> [Video] {
        guard let start = html.range(of: "var ytInitialData = "),
              let end = html.range(of: ";</script>", range: start.upperBound..<html.endIndex),
              let root = try? JSONSerialization.jsonObject(with: Data(html[start.upperBound..<end.lowerBound].utf8)) as? [String: Any] else {
            return []
        }
        func object(_ path: [String], in root: [String: Any]) -> Any? {
            path.reduce(root as Any?) { current, key in (current as? [String: Any])?[key] }
        }
        func text(_ field: Any?) -> String {
            guard let value = field as? [String: Any] else { return "" }
            if let text = value["simpleText"] as? String { return text }
            return (value["runs"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined()
        }
        let sections = object(["contents", "twoColumnSearchResultsRenderer", "primaryContents",
                               "sectionListRenderer", "contents"], in: root) as? [[String: Any]] ?? []
        return sections.flatMap { section in
            let items = object(["itemSectionRenderer", "contents"], in: section) as? [[String: Any]] ?? []
            return items.compactMap { item -> Video? in
                guard let video = item["videoRenderer"] as? [String: Any],
                      let id = video["videoId"] as? String else { return nil }
                let channel = text(video["ownerText"] ?? video["longBylineText"])
                return Video(id: id, title: text(video["title"]), channel: channel)
            }
        }
    }

    static func select(_ videos: [Video], for request: MusicRequest) -> Video? {
        let title = MusicRequest.normalized(request.title)
        guard !title.isEmpty else { return nil }
        let artist = request.artist.map(MusicRequest.normalized)
        var best: [String: Video] = [:]
        var bestScore = 0
        for video in videos where video.watchURL != nil && !video.channel.isEmpty {
            let name = MusicRequest.normalized(video.title)
            let channel = MusicRequest.normalized(video.channel)
            let topic = channel.hasSuffix(" topic")
            let song = name.replacingOccurrences(of: #" (?:official (?:music )?video|official audio|audio|lyrics|lyric video)$"#,
                                                  with: "", options: .regularExpression)
            let score: Int
            if let artist {
                let brand = channel.replacingOccurrences(of: #" (?:topic|official)$"#, with: "", options: .regularExpression)
                guard song == title || song == artist + " " + title || song == title + " " + artist else { continue }
                if brand == artist || channel == artist + "vevo" { score = topic ? 5 : 4 }
                else if name == artist + " " + title || name == title + " " + artist { score = 3 }
                else if song != title { score = 1 }
                else { continue }
            } else {
                guard song == title else { continue }
                score = topic ? 2 : 1
            }
            if score > bestScore {
                bestScore = score
                best.removeAll(keepingCapacity: true)
            }
            if score == bestScore { best[video.id] = video }
        }
        return best.count == 1 ? best.values.first : nil
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
