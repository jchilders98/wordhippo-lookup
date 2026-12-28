import Foundation

/// Chooses a curated Wikiquote topic page before falling back to noisy search hits.
enum WikiquoteResolver {
    static let synonymLimit = 2

    /// Titles to try as curated topic pages: the searched word, then 1–2 synonyms.
    static func topicCandidates(word: String, synonyms: [String]) -> [String] {
        var out: [String] = []
        let primary = word.trimmingCharacters(in: .whitespacesAndNewlines)
        if !primary.isEmpty { out.append(primary) }
        for s in topSynonyms(synonyms, excluding: primary) where out.count < 1 + synonymLimit {
            out.append(s)
        }
        return out
    }

    static func topSynonyms(_ synonyms: [String], excluding word: String, limit: Int = synonymLimit) -> [String] {
        var seen = Set<String>([word.lowercased()])
        var out: [String] = []
        for raw in synonyms {
            let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = s.lowercased()
            if s.isEmpty || seen.contains(key) { continue }
            seen.insert(key)
            out.append(s)
            if out.count >= limit { break }
        }
        return out
    }

    static func synonyms(from events: [ResultEvent], excluding word: String, limit: Int = synonymLimit) -> [String] {
        let words: [String] = events.compactMap { ev in
            if case .word(let text, let lookup, let more) = ev, !more {
                return lookup.isEmpty ? text : lookup
            }
            return nil
        }
        return topSynonyms(words, excluding: word, limit: limit)
    }

    /// A usable curated topic page: exists and still has attributed quotes after noise stripping.
    static func isCuratedTopicPage(_ page: WikiquotePage) -> Bool {
        return !page.missing && !page.title.isEmpty && !page.quotes.isEmpty && !isNoisyTitle(page.title)
    }

    /// Topic label shown when a synonym page is used (`Topic: Flattery`).
    static func topicLabel(query: String, page: WikiquotePage, usedSynonym: String?) -> String? {
        guard let syn = usedSynonym, !syn.isEmpty else { return nil }
        if page.title.compare(query, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame {
            return nil
        }
        return page.title.isEmpty ? syn : page.title
    }

    static func headerNote(page: WikiquotePage) -> String {
        var parts = ["From Wikiquote", "CC BY-SA", page.title]
        if let topic = page.topicLabel, !topic.isEmpty {
            parts.append("Topic: \(topic)")
        }
        return parts.joined(separator: " · ")
    }

    // MARK: Search fallback ranking

    static func isNoisyTitle(_ title: String) -> Bool {
        let t = title.lowercased()
        let suffixes = [
            "(film)", "(movie)", "(tv series)", "(tv programme)", "(tv program)",
            "(television series)", "(miniseries)", "(sitcom)", "(anime)",
            "(video game)", "(videogame)", "(soundtrack)",
        ]
        if suffixes.contains(where: { t.contains($0) }) { return true }
        if t.range(of: #"\(season\s+\d+"#, options: .regularExpression) != nil { return true }
        if t.contains("(season ") { return true }
        return false
    }

    static func isNoisyCategories(_ categories: [String]) -> Bool {
        let blob = categories.joined(separator: " ").lowercased()
        let needles = [
            " films", " film)", "television", "tv series", "sitcom", "anime",
            "video game", "video games", "animated series", "television series",
            "american films", "english-language films",
        ]
        // Category titles look like "Category:1990 American films"
        if blob.contains("category:") && (blob.contains("film") || blob.contains("television")
            || blob.contains("sitcom") || blob.contains("anime") || blob.contains("video game")) {
            return true
        }
        return needles.contains { blob.contains($0) }
    }

    static func isDialogueHeavy(wikitext: String) -> Bool {
        let lower = wikitext.lowercased()
        let dialogue = lower.components(separatedBy: "==dialogue").count - 1
            + lower.components(separatedBy: "== dialogue").count - 1
        if dialogue == 0 { return false }
        let quotes = wikitext.split(separator: "\n").filter { $0.trimmingCharacters(in: .whitespaces).hasPrefix("* ") }.count
        return dialogue >= 1 && quotes < 4
    }

    /// Lower score = better. Noisy media pages are pushed down or dropped.
    static func score(_ hit: WikiquoteSearchHit, query: String) -> Int {
        var s = hit.index * 10
        if isNoisyTitle(hit.title) { s += 1000 }
        if isNoisyCategories(hit.categories) { s += 800 }
        let q = query.lowercased()
        let title = hit.title.lowercased()
        if title == q { s -= 50 }
        if title.hasPrefix(q) { s -= 10 }
        // Prefer short topic/author titles over long media titles.
        if hit.title.count > 40 { s += 15 }
        return s
    }

    static func rankSearchHits(_ hits: [WikiquoteSearchHit], query: String, dropNoisy: Bool = true) -> [WikiquoteSearchHit] {
        let filtered = dropNoisy ? hits.filter { !isNoisyTitle($0.title) && !isNoisyCategories($0.categories) } : hits
        let pool = filtered.isEmpty ? hits : filtered
        return pool.sorted { a, b in
            let sa = score(a, query: query), sb = score(b, query: query)
            if sa != sb { return sa < sb }
            return a.index < b.index
        }
    }

    static func bestSearchTitle(_ hits: [WikiquoteSearchHit], query: String) -> String? {
        return rankSearchHits(hits, query: query).first?.title
    }

    /// Apply synonym topic metadata after a page is chosen.
    static func annotate(_ page: WikiquotePage, query: String, usedSynonym: String?) -> WikiquotePage {
        var p = page
        p.topicLabel = topicLabel(query: query, page: page, usedSynonym: usedSynonym)
        return p
    }
}
