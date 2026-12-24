import Foundation

/// Offline / Wikiquote tabs. Kept separate from `LookupTab` so WordHippo URL
/// routing and `Settings.lastTab` stay pinned to Synonyms…Sentences.
enum ReferenceTab: String, CaseIterable, Codable {
    case quotes, lore, wikiquote

    var title: String {
        switch self {
        case .quotes: return "Quotes"
        case .lore: return "Lore"
        case .wikiquote: return "Wikiquote"
        }
    }

    /// SQLite `kind` for the offline tabs. Wikiquote is fetched live.
    var sqliteKind: String? {
        switch self {
        case .quotes: return "quote"
        case .lore: return "lore"
        case .wikiquote: return nil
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
        let text = body.isEmpty ? snippet : body
        lines.append(text)
        var attrib: [String] = []
        if !author.isEmpty { attrib.append(author) }
        if !source.isEmpty { attrib.append(source) }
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
