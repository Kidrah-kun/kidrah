import Foundation

struct ChromeCommand: Equatable {
    let url: URL
    let response: String

    static func parse(_ raw: String) -> ChromeCommand? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let searchPattern = #"(?i)^(?:(?:search|look up)\s+(?:for\s+)?)(.+)$"#
        if let match = text.range(of: searchPattern, options: .regularExpression), match == text.startIndex..<text.endIndex,
           let prefix = text.range(of: #"(?i)^(?:search|look up)\s+(?:for\s+)?"#, options: .regularExpression) {
            var query = String(text[prefix.upperBound...])
            let youtube = query.range(of: #"(?i)\s+on youtube[.!?]?$"#, options: .regularExpression)
            if let youtube { query.removeSubrange(youtube) }
            let google = query.range(of: #"(?i)\s+(?:on google|in chrome)[.!?]?$"#, options: .regularExpression)
            if let google { query.removeSubrange(google) }
            guard !query.isEmpty, query.count <= 600 else { return nil }
            let host = youtube != nil ? "www.youtube.com" : "www.google.com"
            var url = URLComponents()
            url.scheme = "https"
            url.host = host
            url.path = youtube != nil ? "/results" : "/search"
            url.queryItems = [URLQueryItem(name: youtube != nil ? "search_query" : "q", value: query)]
            return url.url.map { ChromeCommand(url: $0, response: youtube != nil ? "I opened the YouTube results in Chrome." : "I opened the search results in Chrome.") }
        }

        let openPattern = #"(?i)^open\s+"#
        guard let prefix = text.range(of: openPattern, options: .regularExpression) else { return nil }
        let target = String(text[prefix.upperBound...]).replacingOccurrences(
            of: #"(?i)\s+in chrome[.!?]?$"#, with: "", options: .regularExpression)
        let aliases = ["youtube": "www.youtube.com", "gmail": "mail.google.com", "google": "www.google.com",
                       "linkedin": "www.linkedin.com", "telegram": "web.telegram.org", "whatsapp": "web.whatsapp.com"]
        let address = aliases[target.lowercased()] ?? target
        guard !address.contains(where: \.isWhitespace),
              let components = URLComponents(string: address.contains("://") ? address : "https://" + address),
              components.scheme?.lowercased() == "https", components.user == nil, components.password == nil,
              let host = components.host, host.contains("."), let url = components.url else { return nil }
        return ChromeCommand(url: url, response: "I opened \(host) in Chrome.")
    }
}
