import Foundation

/// Offline / Wikiquote tabs. Kept separate from `LookupTab` so WordHippo URL
/// routing and `Settings.lastTab` stay pinned to Synonyms…Sentences.
enum ReferenceTab: String, CaseIterable, Codable {
    case etymology, quotes, lore, wikiquote

    var title: String {
        switch self {
        case .etymology: return "Etymology"
        case .quotes: return "Quotes"
        case .lore: return "Phrase & Fable"
        case .wikiquote: return "Wikiquote"
        }
    }

    /// SQLite `kind` for the offline tabs. Wikiquote and Etymology are fetched live.
    var sqliteKind: String? {
        switch self {
        case .quotes: return "quote"
        case .lore: return "lore"
        case .wikiquote, .etymology: return nil
        }
    }
}

enum ReferenceKind: String, Codable {
    case quote, lore
}

/// One card shown on Quotes / Lore / Wikiquote.
struct ReferenceHit: Equatable, Codable {
    var id: String
    var title: String
    var author: String
    var snippet: String
    var body: String
    var source: String
    var sourceURL: String?

    /// Clipboard text: quote/entry plus attribution. Never written into the target app.
    var clipboardText: String {
        var lines: [String] = []
        let text = GutenbergMarkup.stripItalics(body.isEmpty ? snippet : body)
        lines.append(text)
        var attrib: [String] = []
        if !author.isEmpty { attrib.append(GutenbergMarkup.stripItalics(author)) }
        if !source.isEmpty { attrib.append(GutenbergMarkup.stripItalics(source)) }
        if !attrib.isEmpty { lines.append("— " + attrib.joined(separator: ", ")) }
        if let u = sourceURL, !u.isEmpty { lines.append(u) }
        return lines.joined(separator: "\n")
    }
}

enum ReferenceSearchStatus: Equatable {
    case ok
    case missingDatabase
    case emptyQuery
    case noHits
    case error(String)
}

struct ReferenceSearchResult: Equatable {
    var hits: [ReferenceHit]
    var status: ReferenceSearchStatus
    var elapsedMs: Double
}

/// Card subtitle rules: quote cards never repeat the quote text as a title.
enum ReferenceCard {
    static func heading(kind: ReferenceKind, title: String, body: String) -> String {
        if kind == .quote { return "" }
        if isDuplicateTitle(title, body: body) { return "" }
        return title
    }

    static func subtitle(kind: ReferenceKind, title: String, body: String, author: String) -> String {
        var parts: [String] = []
        let head = heading(kind: kind, title: title, body: body)
        if !head.isEmpty { parts.append(head) }
        if !author.isEmpty { parts.append(author) }
        return parts.joined(separator: " · ")
    }

    static func isDuplicateTitle(_ title: String, body: String) -> Bool {
        let t = normalize(title)
        let b = normalize(body)
        guard !t.isEmpty, !b.isEmpty else { return false }
        return t == b || b.hasPrefix(t) || t.hasPrefix(b)
    }

    private static func normalize(_ s: String) -> String {
        return s.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }
}
