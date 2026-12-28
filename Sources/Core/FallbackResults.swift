import Foundation

/// Offline-of-WordHippo fallbacks: Datamuse word lists and Wiktionary definitions,
/// examples, synonyms, and antonyms. Produces the same ResultEvent stream the panel already renders.
enum FallbackResults {
    static func datamuseURL(word: String, tab: LookupTab) -> URL? {
        let q = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return nil }
        var c = URLComponents(string: "https://api.datamuse.com/words")
        switch tab {
        case .synonyms:
            c?.queryItems = [URLQueryItem(name: "rel_syn", value: q), URLQueryItem(name: "max", value: "40")]
        case .antonyms:
            c?.queryItems = [URLQueryItem(name: "rel_ant", value: q), URLQueryItem(name: "max", value: "40")]
        case .rhymes:
            c?.queryItems = [URLQueryItem(name: "rel_rhy", value: q), URLQueryItem(name: "max", value: "40")]
        case .meaning, .sentences:
            return nil
        }
        return c?.url
    }

    /// "Means like" — used only when Datamuse has no strict synonyms.
    static func datamuseMeansLikeURL(word: String) -> URL? {
        var c = URLComponents(string: "https://api.datamuse.com/words")
        c?.queryItems = [URLQueryItem(name: "ml", value: word), URLQueryItem(name: "max", value: "24")]
        return c?.url
    }

    static func wiktionaryDefinitionURL(word: String) -> URL? {
        let slug = word.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? word
        return URL(string: "https://en.wiktionary.org/api/rest_v1/page/definition/\(slug)")
    }

    static func wiktionaryWikitextURL(word: String) -> URL? {
        var c = URLComponents(string: "https://en.wiktionary.org/w/api.php")
        c?.queryItems = [
            URLQueryItem(name: "action", value: "parse"),
            URLQueryItem(name: "page", value: word),
            URLQueryItem(name: "prop", value: "wikitext"),
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "formatversion", value: "2"),
            URLQueryItem(name: "redirects", value: "1"),
        ]
        return c?.url
    }

    static func parseDatamuse(_ data: Data, excluding word: String) -> [String] {
        guard let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        var out: [String] = []
        var seen = Set<String>()
        let skip = word.lowercased()
        for item in arr {
            guard let w = item["word"] as? String else { continue }
            let t = w.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty, t.lowercased() != skip else { continue }
            if seen.insert(t.lowercased()).inserted { out.append(t) }
        }
        return out
    }

    static func wordEvents(_ words: [String], section: String) -> [ResultEvent] {
        guard !words.isEmpty else { return [] }
        var ev: [ResultEvent] = [.section(section)]
        for (i, w) in words.enumerated() {
            ev.append(.word(text: w, lookup: w, more: i >= 30))
        }
        return ev
    }

    static func meaningEvents(fromDefinitionJSON data: Data) -> [ResultEvent] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = obj["en"] as? [[String: Any]] else { return [] }
        var ev: [ResultEvent] = []
        for entry in entries {
            let pos = (entry["partOfSpeech"] as? String) ?? "Meaning"
            let defs = entry["definitions"] as? [[String: Any]] ?? []
            guard !defs.isEmpty else { continue }
            ev.append(.section(pos))
            for d in defs.prefix(12) {
                let html = d["definition"] as? String ?? ""
                let plain = WordUtil.plainText(fromHTML: html)
                guard !plain.isEmpty else { continue }
                ev.append(.definition(WordUtil.escapeHTML(plain)))
            }
        }
        return ev
    }

    static func wikitext(fromAPI data: Data) -> String {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let parse = obj["parse"] as? [String: Any] else { return "" }
        if let s = parse["wikitext"] as? String { return s }
        if let box = parse["wikitext"] as? [String: Any], let s = box["*"] as? String { return s }
        return ""
    }

    static func englishWikitext(_ wikitext: String) -> String {
        return EtymologyParser.englishSection(wikitext)
    }

    static func wikiList(_ wikitext: String, template: String) -> [String] {
        let english = englishWikitext(wikitext)
        var out: [String] = []
        var seen = Set<String>()
        let needle = "{{" + template + "|"
        var search = english.startIndex
        while let r = english.range(of: needle, range: search..<english.endIndex) {
            guard let end = english.range(of: "}}", range: r.upperBound..<english.endIndex) else { break }
            let inner = String(english[r.upperBound..<end.lowerBound])
            let parts = inner.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
            // {{syn|en|acme|apex}} — drop the language code.
            for p in parts.dropFirst() {
                if p.contains("=") { continue }
                let w = p.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
                guard !w.isEmpty, w != "en" else { continue }
                if seen.insert(w.lowercased()).inserted { out.append(w) }
            }
            search = end.upperBound
        }
        return out
    }

    static func sentenceEvents(wikitext: String, word: String) -> [ResultEvent] {
        let english = englishWikitext(wikitext)
        var ev: [ResultEvent] = []
        let needle = "{{ux|"
        var search = english.startIndex
        while let r = english.range(of: needle, range: search..<english.endIndex) {
            guard let end = english.range(of: "}}", range: r.upperBound..<english.endIndex) else { break }
            let inner = String(english[r.upperBound..<end.lowerBound])
            let parts = splitTemplateArgs(inner)
            // {{ux|en|Winning the '''zenith''' ...}}
            let sentence = parts.count >= 2 ? parts[1] : (parts.last ?? "")
            let cleaned = sentence.replacingOccurrences(of: "'''", with: "")
                .replacingOccurrences(of: "''", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if cleaned.count >= 8 {
                ev.append(.sentence(highlight(cleaned, word: word)))
            }
            search = end.upperBound
            if ev.count >= 12 { break }
        }
        if !ev.isEmpty { ev.insert(.section("Sentences"), at: 0) }
        return ev
    }

    static func sourceLabel(for tab: LookupTab, usedMeansLike: Bool) -> String {
        switch tab {
        case .synonyms:
            return usedMeansLike ? "Related words from Datamuse and Wiktionary" : "Synonyms from Datamuse and Wiktionary"
        case .antonyms: return "Antonyms from Datamuse and Wiktionary"
        case .rhymes: return "Rhymes from Datamuse"
        case .meaning: return "Definitions from Wiktionary"
        case .sentences: return "Examples from Wiktionary"
        }
    }

    private static func highlight(_ sentence: String, word: String) -> String {
        let escaped = WordUtil.escapeHTML(sentence)
        guard !word.isEmpty else { return escaped }
        let pattern = NSRegularExpression.escapedPattern(for: word)
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return escaped }
        let ns = escaped as NSString
        let range = NSRange(location: 0, length: ns.length)
        var out = ""
        var last = 0
        re.enumerateMatches(in: escaped, options: [], range: range) { m, _, _ in
            guard let m = m else { return }
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            out += "<b>" + ns.substring(with: m.range) + "</b>"
            last = m.range.location + m.range.length
        }
        out += ns.substring(from: last)
        return out
    }

    private static func splitTemplateArgs(_ inner: String) -> [String] {
        var parts: [String] = []
        var cur = ""
        for c in inner {
            if c == "|" { parts.append(cur); cur = "" }
            else { cur.append(c) }
        }
        parts.append(cur)
        return parts
    }
}
