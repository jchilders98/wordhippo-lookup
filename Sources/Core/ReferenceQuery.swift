import Foundation

/// Builds FTS5 MATCH strings: prefix terms (`word*`), no Porter stemming.
enum ReferenceQuery {
    /// Tokenize a lookup the same way the panel normalizes a selection.
    static func tokens(_ raw: String) -> [String] {
        let lowered = raw.lowercased()
        var out: [String] = []
        var cur = ""
        for ch in lowered {
            if ch.isLetter || ch.isNumber || ch == "'" {
                cur.append(ch)
            } else if !cur.isEmpty {
                let t = cur.replacingOccurrences(of: "'", with: "")
                if !t.isEmpty { out.append(t) }
                cur = ""
            }
        }
        if !cur.isEmpty {
            let t = cur.replacingOccurrences(of: "'", with: "")
            if !t.isEmpty { out.append(t) }
        }
        return out
    }

    /// FTS5 MATCH expression. Each token is quoted and given a prefix star.
    /// Empty / punctuation-only input yields "".
    static func matchExpression(_ raw: String) -> String {
        let toks = tokens(raw)
        guard !toks.isEmpty else { return "" }
        return toks.map { "\"\($0)\"*" }.joined(separator: " ")
    }

    /// Strip FTS snippet markers down to plain text (tests / clipboard fallback).
    static func plainSnippet(_ marked: String) -> String {
        return marked
            .replacingOccurrences(of: "<mark>", with: "")
            .replacingOccurrences(of: "</mark>", with: "")
            .replacingOccurrences(of: "[", with: "")
            .replacingOccurrences(of: "]", with: "")
    }
}
