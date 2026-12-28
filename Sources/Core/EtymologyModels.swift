import Foundation

/// One cleaned etymology block from an English Wiktionary entry.
struct EtymologySense: Equatable, Codable {
    var heading: String
    var origin: String
    var text: String
    var firstAttested: String?
}

/// Parsed etymology for one dictionary word.
struct EtymologyEntry: Equatable, Codable {
    var word: String
    var title: String
    var senses: [EtymologySense]
    var wiktionaryURL: String
    var etymonlineURL: String
    var missing: Bool

    var isEmpty: Bool { missing || senses.isEmpty }

    var clipboardText: String {
        var lines: [String] = []
        for s in senses {
            if senses.count > 1 { lines.append(s.heading) }
            if !s.origin.isEmpty { lines.append(s.origin) }
            lines.append(s.text)
            if let a = s.firstAttested, !a.isEmpty { lines.append(a) }
            lines.append("")
        }
        lines.append("Wiktionary · CC BY-SA")
        if !wiktionaryURL.isEmpty { lines.append(wiktionaryURL) }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum EtymologyQuery {
    /// Single dictionary tokens only. Phrases hide the Etymology tab.
    static func isEligible(_ word: String) -> Bool {
        let t = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, t.count <= 40 else { return false }
        if t.contains(where: { $0.isWhitespace || $0.isNewline }) { return false }
        return t.contains(where: { $0.isLetter })
    }

    static func lookupWord(_ word: String) -> String {
        return word.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

enum EtymologyTabPhase: Equatable {
    case idle
    case loading
    case ready
    case empty(String)

    static func afterClick(eligible: Bool, entryReady: Bool, finished: Bool) -> EtymologyTabPhase {
        if !eligible { return .empty("No etymology found") }
        if entryReady { return .ready }
        if finished { return .empty("No etymology found") }
        return .loading
    }
}

enum EtymologyFetchLimits {
    static let requestTimeout: TimeInterval = 6
    static let totalTimeout: TimeInterval = 7
}
