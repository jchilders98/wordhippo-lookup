import Foundation

/// The result tabs. Every tab maps onto one verified wordhippo.com URL pattern:
///   https://www.wordhippo.com/what-is/<path>/<word-or-phrase_with_underscores>.html
enum LookupTab: String, CaseIterable, Codable {
    case synonyms, antonyms, meaning, rhymes, sentences

    var title: String {
        switch self {
        case .synonyms: return "Synonyms"
        case .antonyms: return "Antonyms"
        case .meaning: return "Meaning"
        case .rhymes: return "Rhymes"
        case .sentences: return "Sentences"
        }
    }

    var path: String {
        switch self {
        case .synonyms: return "another-word-for"
        case .antonyms: return "the-opposite-of"
        case .meaning: return "the-meaning-of-the-word"
        case .rhymes: return "words-that-rhyme-with"
        case .sentences: return "sentences-with-the-word"
        }
    }
}

/// One renderable unit produced by the incremental parser. The UI appends these as they arrive.
enum ResultEvent: Codable, Equatable {
    case section(String)                                   // "Adjective", "Rhyming Words", ...
    case desc(String)                                      // sense description for the group below it
    case example(String)                                   // example sentence for the group
    case word(text: String, lookup: String, more: Bool)    // a clickable word chip; `more` = behind "more ❯"
    case definition(String)                                // sanitized inline HTML (<a class="wl" data-w>, <i>, <b>)
    case sentence(String)                                  // sanitized inline HTML

    /// Shape consumed by the JS side (`WH.apply`).
    var jsonObject: [String: Any] {
        switch self {
        case .section(let s): return ["t": "sec", "s": s]
        case .desc(let s): return ["t": "desc", "s": s]
        case .example(let s): return ["t": "ex", "s": s]
        case .word(let text, let lookup, let more): return ["t": "w", "w": text, "l": lookup, "m": more ? 1 : 0]
        case .definition(let h): return ["t": "def", "h": h]
        case .sentence(let h): return ["t": "sent", "h": h]
        }
    }

    static func jsonString(_ events: [ResultEvent]) -> String {
        let arr = events.map { $0.jsonObject }
        guard let data = try? JSONSerialization.data(withJSONObject: arr, options: []),
              let s = String(data: data, encoding: .utf8) else { return "[]" }
        return s
    }
}
