import Foundation

// MARK: - Wikipedia matching

enum WikiMatch {
    static func norm(_ s: String) -> String {
        var t = s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
        if let p = t.range(of: " (") { t = String(t[..<p.lowerBound]) }
        t = t.replacingOccurrences(of: "’", with: "'").replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: "")
        var words = t.split(separator: " ").map(String.init)
        if words.first == "the" { words.removeFirst() }
        for (i, w) in words.enumerated() where w == "&" { words[i] = "and" }
        return words.joined(separator: " ")
    }

    static func roleKeywords(_ roleHint: String) -> [String] {
        switch NameHonorifics.roleHint(from: roleHint) {
        case "judge", "justice": return ["judge", "justice"]
        case "doctor": return ["doctor", "physician", "dr."]
        case "professor": return ["professor", "prof."]
        case "senator": return ["senator"]
        case "representative": return ["representative", "congress"]
        case "governor": return ["governor"]
        case "president": return ["president"]
        case "mayor": return ["mayor"]
        case "general": return ["general"]
        default: return [roleHint.lowercased()]
        }
    }

    static func descriptionMentionsRole(_ description: String, roleHint: String) -> Bool {
        let d = description.lowercased()
        return roleKeywords(roleHint).contains { d.contains($0) }
    }

    /// best = title to show; alternatives = other plausible pages (for "Not the right one?").
    /// `roleHint` (e.g. "judge") boosts a person whose Wikipedia description mentions that role.
    static func choose(query: String, pages: [[String: Any]], roleHint: String? = nil) -> (best: String?, alternatives: [[String: String]]) {
        let q = norm(query)
        let qTokens = Set(q.split(separator: " ").map(String.init))
        var best: String?
        var alts: [[String: String]] = []
        var others: [[String: String]] = []
        for p in pages {
            guard let title = p["title"] as? String else { continue }
            let desc = p["description"] as? String ?? ""
            let entry = ["t": title, "sub": desc, "wiki": title]
            let nt = norm(title), nm = norm(p["matched_title"] as? String ?? "")
            let tTokens = Set(nt.split(separator: " ").map(String.init))
            let exact = nt == q || nm == q
            let tokenMatch = qTokens.isSubset(of: tTokens)
            if exact && best == nil { best = title; continue }
            if tokenMatch || exact { alts.append(entry) } else { others.append(entry) }
        }
        if let role = roleHint, !role.isEmpty {
            if let hit = alts.first(where: { descriptionMentionsRole($0["sub"] ?? "", roleHint: role) }) {
                if let current = best, current != hit["wiki"] {
                    alts.insert(["t": current, "sub": "", "wiki": current], at: 0)
                }
                best = hit["wiki"]
                alts.removeAll { $0["wiki"] == best }
            }
        }
        if best == nil, let first = alts.first, qTokens.count >= 2 || alts.count == 1 {
            best = first["wiki"]; alts.removeFirst()
        }
        if best == nil { return (nil, Array((alts + others).prefix(4))) }
        return (best, Array(alts.prefix(4)))
    }
}
