import Foundation

struct ChromeCommand: Equatable {
    let url: URL
    let response: String
    var chromeOnly = false
    var search = false
    var implicitSearch: String? = nil

    static func parse(_ raw: String, site: String? = nil) -> ChromeCommand? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let engines = [
            "google": ("www.google.com", "/search", "q"),
            "youtube": ("www.youtube.com", "/results", "search_query"),
            "duckduckgo": ("duckduckgo.com", "/", "q"),
            "wikipedia": ("en.wikipedia.org", "/w/index.php", "search"),
            "amazon": ("www.amazon.com", "/s", "k"),
            "reddit": ("www.reddit.com", "/search/", "q"),
            "github": ("github.com", "/search", "q"),
            "netflix": ("www.netflix.com", "/search", "q"),
            "instagram": ("www.instagram.com", "/explore/search/keyword/", "q"),
            "x": ("x.com", "/search", "q"),
            "google maps": ("www.google.com", "/maps/search/", "q"),
            "perplexity": ("www.perplexity.ai", "/search", "q")
        ]
        var query: String?
        var implicit = false
        var engine = engines.first { $0.value.0 == site }?.key ?? "google"
        if let prefix = text.range(of: #"(?i)^(?:search|look up)\s+(?:for\s+)?"#, options: .regularExpression) {
            query = String(text[prefix.upperBound...])
            implicit = true
            for name in engines.keys {
                if let suffix = query?.range(of: "(?i)\\s+(?:on|in) \(name)[.!?]?$", options: .regularExpression) {
                    query?.removeSubrange(suffix)
                    engine = name
                    implicit = false
                    break
                }
                if let prefix = query?.range(of: "(?i)^\(name)\\s+for\\s+", options: .regularExpression) {
                    query?.removeSubrange(prefix)
                    engine = name
                    implicit = false
                    break
                }
            }
        } else if let prefix = text.range(of: #"(?i)^google\s+"#, options: .regularExpression) {
            engine = "google"
            query = String(text[prefix.upperBound...])
        }
        if let query, !query.isEmpty, query.count <= 600, let (host, path, parameter) = engines[engine] {
            var url = URLComponents()
            url.scheme = "https"
            url.host = host
            url.path = path
            url.queryItems = [URLQueryItem(name: parameter, value: query)]
            return url.url.map { ChromeCommand(url: $0,
                response: engine == "youtube" ? "Opened YouTube search results." : "Opened search results.",
                search: true, implicitSearch: implicit ? query : nil) }
        }

        guard let prefix = text.range(of: #"(?i)^(?:open|go to|visit)\s+"#, options: .regularExpression) else { return nil }
        let target = String(text[prefix.upperBound...])
            .replacingOccurrences(of: #"(?i)\s+in chrome[.!?]?$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let aliases = ["youtube": "www.youtube.com", "gmail": "mail.google.com", "google": "www.google.com",
                       "linkedin": "www.linkedin.com", "telegram": "web.telegram.org", "whatsapp": "web.whatsapp.com",
                       "github": "github.com", "reddit": "www.reddit.com", "netflix": "www.netflix.com",
                       "wikipedia": "en.wikipedia.org", "amazon": "www.amazon.com", "notion": "www.notion.so",
                       "youtube homepage": "www.youtube.com", "youtube subscriptions": "www.youtube.com/feed/subscriptions",
                       "youtube history": "www.youtube.com/feed/history", "youtube watch later": "www.youtube.com/playlist?list=WL",
                       "instagram": "www.instagram.com", "instagram reels": "www.instagram.com/reels/",
                       "instagram messages": "www.instagram.com/direct/inbox/", "reddit popular": "www.reddit.com/r/popular/",
                       "twitch": "www.twitch.tv", "figma": "www.figma.com", "chatgpt": "chatgpt.com", "claude": "claude.ai",
                       "hacker news": "news.ycombinator.com"]
        let key = target.lowercased().trimmingCharacters(in: .punctuationCharacters)
        let address = aliases[key] ?? target.replacingOccurrences(of: #"(?i)\s+dot\s+"#, with: ".", options: .regularExpression)
        guard !address.contains(where: \.isWhitespace),
              let components = URLComponents(string: address.contains("://") ? address : "https://" + address),
              components.scheme?.lowercased() == "https", components.user == nil, components.password == nil,
              let host = components.host, host.contains("."), let url = components.url else { return nil }
        return ChromeCommand(url: url, response: "Opened \(host).", chromeOnly: text.lowercased().contains(" in chrome"))
    }
}
