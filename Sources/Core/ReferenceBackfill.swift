import Foundation

/// Project Gutenberg `_italic_` cleanup for display and clipboard.
enum GutenbergMarkup {
    static func stripItalics(_ s: String) -> String {
        guard s.contains("_") else { return s }
        var out = s
        while let re = try? NSRegularExpression(pattern: "_([^_]{1,240})_", options: [.dotMatchesLineSeparators]),
              re.firstMatch(in: out, range: NSRange(out.startIndex..., in: out)) != nil {
            out = re.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: "$1")
        }
        return out.replacingOccurrences(of: "_", with: "")
    }
}

/// Synonym backfill for sparse Quotes / Phrase & Fable results.
enum ReferenceBackfill {
    static let sparseThreshold = 5
    static let synonymLimit = 8
    static let totalCap = 15

    /// Single-word or short clean synonyms suitable for a local FTS query.
    static func cleanSynonyms(_ synonyms: [String], excluding word: String, limit: Int = synonymLimit) -> [String] {
        var seen = Set<String>([word.lowercased()])
        var out: [String] = []
        for raw in synonyms {
            let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = s.lowercased()
            if s.isEmpty || seen.contains(key) { continue }
            let tokens = s.split(whereSeparator: { $0.isWhitespace })
            if tokens.count > 2 { continue }
            if s.count > 24 { continue }
            if s.rangeOfCharacter(from: CharacterSet.letters.inverted.subtracting(CharacterSet(charactersIn: "-' "))) != nil {
                continue
            }
            seen.insert(key)
            out.append(s)
            if out.count >= limit { break }
        }
        return out
    }

    static func relatedHeader(_ matched: [String]) -> String? {
        guard !matched.isEmpty else { return nil }
        let listed = matched.map { "\"\($0)\"" }.joined(separator: ", ")
        return "Related (\(listed))"
    }

    /// Merge exact hits with synonym hits, dropping duplicate entry IDs.
    static func merge(exact: [ReferenceHit], relatedBySynonym: [(String, [ReferenceHit])], cap: Int = totalCap) -> (related: [ReferenceHit], matched: [String]) {
        var seen = Set(exact.map { $0.id })
        var related: [ReferenceHit] = []
        var matched: [String] = []
        let room = max(0, cap - exact.count)
        for (syn, hits) in relatedBySynonym {
            var added = false
            for hit in hits {
                if related.count >= room { break }
                if seen.contains(hit.id) { continue }
                seen.insert(hit.id)
                related.append(hit)
                added = true
            }
            if added { matched.append(syn) }
            if related.count >= room { break }
        }
        return (related, matched)
    }
}

extension ReferenceHit {
    func cleanedMarkup() -> ReferenceHit {
        var h = self
        h.title = GutenbergMarkup.stripItalics(title)
        h.author = GutenbergMarkup.stripItalics(author)
        h.snippet = GutenbergMarkup.stripItalics(snippet)
        h.body = GutenbergMarkup.stripItalics(body)
        h.source = GutenbergMarkup.stripItalics(source)
        return h
    }
}
