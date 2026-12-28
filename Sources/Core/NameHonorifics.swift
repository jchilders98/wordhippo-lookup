import Foundation

/// Leading titles such as "judge" / "Dr." — stripped case-insensitively before name checks.
enum NameHonorifics {
    static let words: Set<String> = [
        "dr", "dr.", "mr", "mr.", "mrs", "mrs.", "ms", "ms.", "prof", "prof.", "professor", "sen", "sen.", "senator",
        "rep", "rep.", "gov", "gov.", "governor", "judge", "justice", "gen", "gen.", "rev", "rev.", "sir", "dame",
        "president", "secretary", "mayor", "commissioner", "doctor"
    ]

    static func normalized(_ token: String) -> String {
        return token.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".,"))
    }

    static func isHonorific(_ token: String) -> Bool {
        let t = token.lowercased()
        return words.contains(t) || words.contains(normalized(token))
    }

    /// Canonical role used as a Wikipedia description hint.
    static func roleHint(from token: String) -> String {
        switch normalized(token) {
        case "dr", "doctor": return "doctor"
        case "prof", "professor": return "professor"
        case "sen", "senator": return "senator"
        case "rep": return "representative"
        case "gov", "governor": return "governor"
        case "gen": return "general"
        case "rev": return "reverend"
        default: return normalized(token)
        }
    }

    /// Drop leading honorifics while more than one token remains.
    static func stripLeading(_ tokens: [String]) -> (tokens: [String], roleHint: String?) {
        var t = tokens
        var role: String?
        while let f = t.first, isHonorific(f), t.count > 1 {
            if role == nil { role = roleHint(from: f) }
            t.removeFirst()
        }
        return (t, role)
    }

    static func stripLeading(in name: String) -> (name: String, roleHint: String?) {
        let tokens = name.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let stripped = stripLeading(tokens)
        return (stripped.tokens.joined(separator: " "), stripped.roleHint)
    }
}
