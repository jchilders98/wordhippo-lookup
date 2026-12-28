import Cocoa
import NaturalLanguage

/// Decides whether a selection is a proper name (person / organization) — entirely on-device:
/// Apple's NaturalLanguage name tagger + a capitalization heuristic + the system spelling dictionary.
/// No network, no AI calls.
enum NameKind: String { case person, organization, unknown }

struct NameGuess {
    var name: String
    var kind: NameKind
    var roleHint: String? = nil
}

enum NameDetector {
    private static let connectors: Set<String> = [
        "of", "the", "for", "and", "&", "de", "da", "del", "della", "di", "du", "van", "von", "der", "den",
        "la", "le", "al", "bin", "y", "on", "in", "at", "to", "st.", "e"
    ]
    static let orgWords: Set<String> = [
        "foundation", "institute", "institution", "university", "college", "school", "center", "centre", "council",
        "association", "society", "inc", "inc.", "corp", "corp.", "corporation", "company", "co.", "llc", "ltd",
        "committee", "department", "agency", "party", "fund", "trust", "group", "project", "alliance", "coalition",
        "network", "bank", "times", "post", "news", "journal", "hospital", "commission", "board", "administration",
        "organization", "organisation", "bureau", "office", "union", "federation", "league", "forum", "academy",
        "laboratory", "laboratories", "labs", "clinic", "church", "ministry", "pac", "action", "caucus", "court",
        "media", "press", "magazine", "review", "times", "tribune", "herald", "gazette", "insider", "partners",
        "capital", "holdings", "pharmaceuticals", "pharma", "technologies", "systems", "industries", "watch",
        "initiative", "research", "policy", "studies", "congress", "senate", "house", "army", "navy", "force"
    ]
    private static let suffixes: Set<String> = ["jr", "jr.", "sr", "sr.", "ii", "iii", "iv", "md", "m.d.", "phd", "ph.d.", "esq", "esq."]
    private static let commonCaps: Set<String> = ["I", "OK", "TV", "AM", "PM", "AI", "ID", "PS", "OR", "US", "UK", "EU", "USA", "COVID", "DNA", "RNA", "FAQ", "CEO", "GDP"]

    private static let articles: Set<String> = ["the", "a", "an"]

    /// Cleans the selection: trims punctuation, drops a trailing possessive and a leading article
    /// ("the New York Times" / "The Washington Post's" → "New York Times" / "Washington Post").
    static func clean(_ raw: String) -> String {
        var s = raw.replacingOccurrences(of: "\u{00A0}", with: " ")
        s = s.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"“”‘’'()[]{},;:!?*_#")))
        for suf in ["’s", "'s"] where s.hasSuffix(suf) { s = String(s.dropLast(2)) }
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: ".,;: "))
        var tokens = s.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        while let f = tokens.first, articles.contains(f.lowercased()), tokens.count > 1 {
            tokens.removeFirst()
        }
        return tokens.joined(separator: " ")
    }

    /// Name without honorifics / suffixes ("Dr. Jay Bhattacharya, MD" -> "Jay Bhattacharya").
    static func personCore(_ name: String) -> [String] {
        var t = name.replacingOccurrences(of: ",", with: " ").split(separator: " ").map(String.init)
        while let f = t.first, NameHonorifics.isHonorific(f), t.count > 1 { t.removeFirst() }
        while let l = t.last, suffixes.contains(l.lowercased()), t.count > 1 { t.removeLast() }
        return t
    }

    static func detect(_ raw: String) -> NameGuess? {
        guard !raw.contains("\n") else { return nil }
        let cleaned = clean(raw)
        guard cleaned.count >= 2, cleaned.count <= 70 else { return nil }
        let stripped = NameHonorifics.stripLeading(in: cleaned)
        let name = stripped.name
        let roleHint = stripped.roleHint
        guard name.count >= 2, name.count <= 70 else { return nil }
        let tokens = name.split(separator: " ").map(String.init)
        guard (1...7).contains(tokens.count) else { return nil }
        guard !name.contains(where: { $0.isNumber }) || tokens.count > 1 else { return nil }
        guard let first = name.first, first.isUppercase else { return nil }

        let significant = tokens.filter { !connectors.contains($0.lowercased()) }
        guard !significant.isEmpty else { return nil }
        // Every significant word must be capitalized (or an acronym like "CDC", or a hyphen/apostrophe name).
        for w in significant {
            guard let c = w.first(where: { $0.isLetter }), c.isUppercase else { return nil }
        }
        let lowerTokens = tokens.map { $0.lowercased().trimmingCharacters(in: .punctuationCharacters) }
        let hasOrgWord = lowerTokens.contains(where: { orgWords.contains($0) })

        // Single word.
        if tokens.count == 1 {
            let w = tokens[0]
            let letters = w.filter { $0.isLetter }
            if letters.count >= 2, letters.count <= 6, letters.allSatisfy({ $0.isUppercase }), !commonCaps.contains(w) {
                return NameGuess(name: w, kind: .organization)            // CDC, FBI, NIH, AEI…
            }
            if hasOrgWord { return nil }                                   // "Congress" etc. — too generic alone
            // A dictionary word that happens to start a sentence ("However", "Happy") is not a name.
            if roleHint == nil, isDictionaryWord(w.lowercased()) { return nil }
            let tag = tagKind(w)
            if roleHint != nil { return NameGuess(name: w, kind: .person, roleHint: roleHint) }
            if tag == .place { return nil }
            return NameGuess(name: w, kind: tag == .organization ? .organization : (tag == .person ? .person : .unknown))
        }

        let tag = tagKind(name)
        if roleHint == nil, tag == .place && !hasOrgWord { return nil }
        if tag == .organization || hasOrgWord { return NameGuess(name: name, kind: .organization, roleHint: roleHint) }
        let person = personCore(name).joined(separator: " ")      // "Dr. Jay Bhattacharya, MD" -> "Jay Bhattacharya"
        if tag == .person || roleHint != nil { return NameGuess(name: person, kind: .person, roleHint: roleHint) }
        // Untagged Title Case: treat as a name unless every word is an ordinary dictionary word
        // ("Happy Birthday", "Big Pharma").
        let core = significant.map { $0.lowercased().trimmingCharacters(in: .punctuationCharacters) }
        if core.allSatisfy({ isDictionaryWord($0) }) { return nil }
        return NameGuess(name: significant.count <= 4 ? person : name, kind: significant.count <= 4 ? .person : .unknown, roleHint: roleHint)
    }

    private enum Tag { case person, organization, place, none }

    private static func tagKind(_ text: String) -> Tag {
        let tagger = NLTagger(tagSchemes: [.nameType])
        // A light sentence frame helps the tagger on bare names.
        let framed = "Yesterday " + text + " said it."
        tagger.string = framed
        let offset = framed.index(framed.startIndex, offsetBy: "Yesterday ".count)
        let range = offset..<framed.index(offset, offsetBy: text.count)
        var counts: [NLTag: Int] = [:]
        tagger.enumerateTags(in: range, unit: .word, scheme: .nameType,
                             options: [.omitWhitespace, .omitPunctuation, .joinNames]) { tag, _ in
            if let t = tag, t == .personalName || t == .organizationName || t == .placeName { counts[t, default: 0] += 1 }
            return true
        }
        if counts[.organizationName, default: 0] > 0 { return .organization }
        if counts[.personalName, default: 0] > 0 { return .person }
        if counts[.placeName, default: 0] > 0 { return .place }
        return .none
    }

    static func isDictionaryWord(_ w: String) -> Bool {
        guard w.count > 1 else { return true }
        let r = NSSpellChecker.shared.checkSpelling(of: w, startingAt: 0, language: "en", wrap: false,
                                                     inSpellDocumentWithTag: 0, wordCount: nil)
        return r.location == NSNotFound
    }

    /// Closed-class and sentence-adverb words. Capitalized, they are almost always a sentence start,
    /// not a name, so we do not spend a network round-trip on them.
    private static let functionWords: Set<String> = [
        "the", "a", "an", "and", "or", "nor", "but", "yet", "so", "if", "of", "for", "to", "in", "on", "at",
        "by", "with", "from", "as", "into", "over", "not", "no", "yes", "please", "thanks", "thank", "dear",
        "hello", "hi", "well", "now", "then", "here", "there", "this", "that", "these", "those",
        "what", "why", "how", "who", "which", "where", "whom", "whose", "whether",
        "however", "therefore", "moreover", "furthermore", "nevertheless", "nonetheless", "meanwhile",
        "although", "because", "unless", "until", "while", "when", "after", "before", "though", "thus",
        "hence", "indeed", "instead", "otherwise", "finally", "also", "still", "just", "even", "really",
        "actually", "basically", "clearly", "obviously", "unfortunately", "interestingly", "similarly",
        "especially", "probably", "perhaps", "maybe", "certainly", "already", "always", "never", "often",
        "sometimes", "usually", "once", "again", "today", "yesterday", "tomorrow"
    ]

    /// Title-case (or acronym) selection that `detect` declined — worth a fast Wikidata check
    /// (e.g. "Plato", a dictionary word the on-device tagger misses). Lowercase ordinary words
    /// and sentence-start function words are excluded so WordHippo is not delayed.
    static func isEntityCheckCandidate(_ raw: String) -> Bool {
        guard !raw.contains("\n") else { return false }
        let cleaned = clean(raw)
        guard cleaned.count >= 2, cleaned.count <= 70 else { return false }
        let name = NameHonorifics.stripLeading(in: cleaned).name
        guard name.count >= 2, name.count <= 70 else { return false }
        guard let first = name.first, first.isUppercase else { return false }
        let tokens = name.split(separator: " ").map(String.init)
        guard (1...7).contains(tokens.count) else { return false }
        let significant = tokens.filter { !connectors.contains($0.lowercased()) }
        guard !significant.isEmpty else { return false }
        for w in significant {
            guard let c = w.first(where: { $0.isLetter }), c.isUppercase else { return false }
        }
        if tokens.count == 1 {
            let w = tokens[0]
            if commonCaps.contains(w) { return false }
            if functionWords.contains(w.lowercased()) { return false }
        }
        return true
    }
}
