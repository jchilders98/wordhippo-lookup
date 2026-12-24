import Foundation

struct WikiquoteQuote: Equatable, Codable {
    var text: String
    var attribution: String
}

struct WikiquotePage: Equatable, Codable {
    var title: String
    var url: String
    var quotes: [WikiquoteQuote]
    var missing: Bool
}

/// Parses Wikiquote MediaWiki API JSON: search hits, page wikitext, extracts.
enum WikiquoteParser {
    static let apiBase = "https://en.wikiquote.org/w/api.php"
    static let pageBase = "https://en.wikiquote.org/wiki/"
    static let licenseNote = "Wikiquote text is available under CC BY-SA 4.0."

    static func pageURL(title: String) -> String {
        let slug = title.replacingOccurrences(of: " ", with: "_")
        let encoded = slug.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? slug
        return pageBase + encoded
    }

    static func searchURL(query: String) -> URL? {
        var c = URLComponents(string: apiBase)
        c?.queryItems = [
            URLQueryItem(name: "action", value: "query"),
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "list", value: "search"),
            URLQueryItem(name: "srsearch", value: query),
            URLQueryItem(name: "srlimit", value: "5"),
            URLQueryItem(name: "srprop", value: "snippet"),
        ]
        return c?.url
    }

    static func pageURLRequest(title: String) -> URL? {
        var c = URLComponents(string: apiBase)
        c?.queryItems = [
            URLQueryItem(name: "action", value: "query"),
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "prop", value: "revisions|info"),
            URLQueryItem(name: "rvprop", value: "content"),
            URLQueryItem(name: "rvslots", value: "main"),
            URLQueryItem(name: "inprop", value: "url"),
            URLQueryItem(name: "redirects", value: "1"),
            URLQueryItem(name: "titles", value: title),
        ]
        return c?.url
    }

    static func parseSearch(_ data: Data) -> [String] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let query = obj["query"] as? [String: Any],
              let search = query["search"] as? [[String: Any]] else { return [] }
        return search.compactMap { $0["title"] as? String }
    }

    static func parsePage(_ data: Data) -> WikiquotePage {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let query = obj["query"] as? [String: Any],
              let pages = query["pages"] as? [String: Any] else {
            return WikiquotePage(title: "", url: "", quotes: [], missing: true)
        }
        for (_, raw) in pages {
            guard let page = raw as? [String: Any] else { continue }
            if page["missing"] != nil {
                return WikiquotePage(title: page["title"] as? String ?? "", url: "", quotes: [], missing: true)
            }
            let title = page["title"] as? String ?? ""
            let url = (page["fullurl"] as? String) ?? pageURL(title: title)
            var wikitext = ""
            if let revs = page["revisions"] as? [[String: Any]], let first = revs.first {
                if let slots = first["slots"] as? [String: Any],
                   let main = slots["main"] as? [String: Any] {
                    wikitext = (main["*"] as? String) ?? (main["content"] as? String) ?? ""
                } else {
                    wikitext = first["*"] as? String ?? ""
                }
            }
            if wikitext.isEmpty, let extract = page["extract"] as? String {
                let quotes = quotesFromExtract(extract)
                return WikiquotePage(title: title, url: url, quotes: quotes, missing: quotes.isEmpty)
            }
            let quotes = quotesFromWikitext(wikitext)
            return WikiquotePage(title: title, url: url, quotes: quotes, missing: false)
        }
        return WikiquotePage(title: "", url: "", quotes: [], missing: true)
    }

    /// Pull `* quote` lines and the following `**` attribution; drop files,
    /// templates, section chrome, and category noise.
    static func quotesFromWikitext(_ wikitext: String) -> [WikiquoteQuote] {
        var quotes: [WikiquoteQuote] = []
        var current: String?
        var attrib: [String] = []
        var skipSection = false

        func flush() {
            guard let text = current else { return }
            let cleaned = cleanWiki(text)
            if isUsableQuote(cleaned) {
                quotes.append(WikiquoteQuote(text: cleaned, attribution: cleanWiki(attrib.joined(separator: " · "))))
            }
            current = nil
            attrib = []
        }

        for rawLine in wikitext.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine).trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("==") {
                flush()
                let heading = line.replacingOccurrences(of: "=", with: "").trimmingCharacters(in: .whitespaces).lowercased()
                skipSection = heading.contains("see also") || heading.contains("external link")
                    || heading.contains("external links")
                continue
            }
            if skipSection { continue }
            if line.hasPrefix("[[File:") || line.hasPrefix("[[Image:") || line.hasPrefix("{{") { continue }
            if line.hasPrefix("**") {
                if current != nil {
                    attrib.append(String(line.drop(while: { $0 == "*" }).trimmingCharacters(in: .whitespaces)))
                }
                continue
            }
            if line.hasPrefix("*") {
                flush()
                current = String(line.drop(while: { $0 == "*" }).trimmingCharacters(in: .whitespaces))
                continue
            }
        }
        flush()
        return quotes
    }

    static func quotesFromExtract(_ extract: String) -> [WikiquoteQuote] {
        var quotes: [WikiquoteQuote] = []
        let blocks = extract.components(separatedBy: "\n\n")
        for block in blocks {
            let lines = block.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            guard let first = lines.first, first.count >= 24 else { continue }
            if first.hasPrefix("==") { continue }
            let attrib = lines.dropFirst().prefix(2).joined(separator: " · ")
            if isUsableQuote(first) {
                quotes.append(WikiquoteQuote(text: first, attribution: attrib))
            }
        }
        return quotes
    }

    static func hits(from page: WikiquotePage, query: String, limit: Int = 30) -> [ReferenceHit] {
        let q = query.lowercased()
        let ranked = page.quotes.sorted { a, b in
            let ac = a.text.lowercased().contains(q) ? 0 : 1
            let bc = b.text.lowercased().contains(q) ? 0 : 1
            return ac < bc
        }
        return ranked.prefix(limit).enumerated().map { i, quote in
            ReferenceHit(
                id: "wq-\(i)-\(page.title)",
                title: quote.text,
                author: quote.attribution,
                snippet: highlight(quote.text, query: query),
                body: quote.text,
                source: "Wikiquote — \(page.title). \(licenseNote)",
                sourceURL: page.url
            )
        }
    }

    static func highlight(_ text: String, query: String) -> String {
        let toks = ReferenceQuery.tokens(query)
        guard !toks.isEmpty else { return WordUtil.escapeHTML(text) }
        var out = WordUtil.escapeHTML(text)
        for t in toks where t.count >= 2 {
            if let re = try? NSRegularExpression(pattern: "\\b(\(NSRegularExpression.escapedPattern(for: t))\\w*)", options: [.caseInsensitive]) {
                let ns = out as NSString
                let matches = re.matches(in: out, range: NSRange(location: 0, length: ns.length)).reversed()
                for m in matches {
                    let piece = ns.substring(with: m.range)
                    out = (out as NSString).replacingCharacters(in: m.range, with: "<mark>\(piece)</mark>")
                }
            }
        }
        return out
    }

    static func cleanWiki(_ s: String) -> String {
        var t = s
        t = t.replacingOccurrences(of: "'''", with: "")
        t = t.replacingOccurrences(of: "''", with: "")
        // [[w:Page|label]] / [[Page|label]] / [[Page]]
        if let re = try? NSRegularExpression(pattern: #"\[\[(?:[^|\]]*\|)?([^\]]+)\]\]"#) {
            t = re.stringByReplacingMatches(in: t, range: NSRange(t.startIndex..., in: t), withTemplate: "$1")
        }
        if let re = try? NSRegularExpression(pattern: #"\{\{[^}]*\}\}"#) {
            t = re.stringByReplacingMatches(in: t, range: NSRange(t.startIndex..., in: t), withTemplate: "")
        }
        t = t.replacingOccurrences(of: "&nbsp;", with: " ")
        t = WordUtil.decodeEntities(t)
        return t.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
    }

    static func isUsableQuote(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.count < 20 { return false }
        let lower = t.lowercased()
        if lower.hasPrefix("see ") || lower.hasPrefix("category:") { return false }
        if t.hasPrefix("[[") { return false }
        return true
    }
}
