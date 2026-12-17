import Foundation

/// Fast "is this a person or an organization?" check against Wikidata, used when the on-device
/// tagger declines a Title-Case selection (e.g. "Plato", which the spelling dictionary accepts).
/// Runs in parallel with the WordHippo fetch; a miss or a timeout leaves the panel on WordHippo.
enum EntityCheck {
    private static let day: TimeInterval = 86_400

    /// Tight-match a search hit to the query (articles and "Inc." suffixes ignored).
    static func isTightMatch(query: String, label: String, matchText: String?) -> Bool {
        let q = norm(query)
        guard !q.isEmpty else { return false }
        if let m = matchText, norm(m) == q { return true }
        let l = norm(label)
        if l == q { return true }
        // "Apple Inc.", "The New York Times" vs "New York Times" / "Apple".
        for suffix in [" inc", " corp", " corporation", " company", " co", " llc", " ltd",
                       " foundation", " university", " college", " institute"] {
            if l == q + suffix { return true }
        }
        // Last-name alias: "Fauci" → "Anthony Fauci".
        let parts = l.split(separator: " ").map(String.init)
        if parts.count >= 2, parts.count <= 4, parts.last == q { return true }
        return false
    }

    static func norm(_ s: String) -> String {
        var t = s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
        if let p = t.range(of: " (") { t = String(t[..<p.lowerBound]) }
        t = t.replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: ".", with: "")
            .replacingOccurrences(of: ",", with: "")
        var words = t.split(separator: " ").map(String.init)
        if let f = words.first, ["the", "a", "an"].contains(f), words.count > 1 { words.removeFirst() }
        for (i, w) in words.enumerated() where w == "&" { words[i] = "and" }
        return words.joined(separator: " ")
    }

    /// Wikidata P31 types we treat as a person or an organization worth a Who? panel.
    static let personTypes: Set<String> = ["Q5"]
    static let orgTypes: Set<String> = [
        "Q43229", "Q6881511", "Q4830453", "Q783794", "Q891723", "Q167037",
        "Q163740", "Q2198779", "Q157031", "Q1664720", "Q31855", "Q327333",
        "Q3918", "Q38723", "Q875538", "Q23002054", "Q2385804", "Q3914", "Q4671277",
        "Q1891413", "Q11032", "Q1110794", "Q1331793", "Q1002697", "Q41298",
        "Q1153191", "Q15242449", "Q11033", "Q15265344", "Q2085381", "Q155271",
        "Q7210356", "Q7278", "Q79913", "Q2659904", "Q178706", "Q1128623",
        "Q4438121", "Q16917", "Q161726", "Q22687", "Q431289", "Q11996084",
        "Q183340", "Q1616075", "Q178049", "Q1331793", "Q35127",
        "Q118140435", "Q18388277"
    ]
    /// Given / family names, taxa, songs, disambiguation pages — never a Who? hit on their own.
    static let skipTypes: Set<String> = [
        "Q101352", "Q202444", "Q12308941", "Q11879590", "Q3409032", "Q1071027",
        "Q5762300", "Q4116221", "Q4167410", "Q4167836", "Q13442814",
        "Q134556", "Q482994", "Q208569", "Q222910", "Q7366", "Q105543609",
        "Q16521", "Q34740", "Q7432"
    ]
    static let placeTypes: Set<String> = [
        "Q515", "Q1549591", "Q1093829", "Q35657", "Q107390", "Q6256", "Q3624078",
        "Q486972", "Q532", "Q5107", "Q23442", "Q8502", "Q23397", "Q4022", "Q82794",
        "Q208511", "Q2264924", "Q17362920", "Q10864048", "Q13212489", "Q15063611",
        "Q200250", "Q174844", "Q51929311", "Q5107", "Q5107", "Q123480"
    ]

    enum Kind { case person, organization, place, skip, other }

    static func classify(p31: [String]) -> Kind {
        let set = Set(p31)
        if !set.isDisjoint(with: personTypes) { return .person }
        // A newspaper that is also "website" is still an organization.
        let org = set.intersection(orgTypes)
        if !org.isEmpty {
            // Website alone is too broad (Q35127); require another org type or a news/company type.
            if org == ["Q35127"] || org == ["Q18388277"] { return .other }
            return .organization
        }
        if !set.isDisjoint(with: placeTypes) { return .place }
        if !set.isDisjoint(with: skipTypes) { return .skip }
        return .other
    }

    /// `completion` is always on the main queue. `nil` = stay on WordHippo.
    static func confirm(name: String, completion: @escaping (NameGuess?) -> Void) {
        guard let url = WhoURL.make("https://www.wikidata.org/w/api.php",
                                    [("action", "wbsearchentities"), ("search", name),
                                     ("language", "en"), ("uselang", "en"),
                                     ("type", "item"), ("limit", "5"), ("format", "json")]) else {
            DispatchQueue.main.async { completion(nil) }
            return
        }
        WhoHTTP.shared.getJSON(url, ttl: 7 * day, timeout: 2.5) { r in
            guard case .success(let j) = r,
                  let hits = (j as? [String: Any])?["search"] as? [[String: Any]], !hits.isEmpty else {
                completion(nil)
                return
            }
            var candidates: [(id: String, label: String)] = []
            for h in hits {
                guard let id = h["id"] as? String else { continue }
                let label = h["label"] as? String ?? ""
                let matchText = (h["match"] as? [String: Any])?["text"] as? String
                guard isTightMatch(query: name, label: label, matchText: matchText) else { continue }
                candidates.append((id, label.isEmpty ? name : label))
            }
            guard !candidates.isEmpty else { completion(nil); return }
            fetchTypes(ids: candidates.map { $0.id }) { types in
                for c in candidates {
                    switch classify(p31: types[c.id] ?? []) {
                    case .person:
                        completion(NameGuess(name: c.label, kind: .person))
                        return
                    case .organization:
                        completion(NameGuess(name: c.label, kind: .organization))
                        return
                    case .place:
                        // A tight place match outranks a later magazine/org with the same name
                        // ("New York" the state, not New York magazine).
                        completion(nil)
                        return
                    case .skip, .other:
                        continue
                    }
                }
                completion(nil)
            }
        }
    }

    private static func fetchTypes(ids: [String], completion: @escaping ([String: [String]]) -> Void) {
        guard !ids.isEmpty,
              let url = WhoURL.make("https://www.wikidata.org/w/api.php",
                                    [("action", "wbgetentities"), ("ids", ids.joined(separator: "|")),
                                     ("props", "claims"), ("format", "json")]) else {
            completion([:]); return
        }
        WhoHTTP.shared.getJSON(url, ttl: 30 * day, timeout: 2.5) { r in
            var out: [String: [String]] = [:]
            if case .success(let j) = r, let ents = (j as? [String: Any])?["entities"] as? [String: Any] {
                for (k, v) in ents {
                    guard let claims = (v as? [String: Any])?["claims"] as? [String: Any],
                          let list = claims["P31"] as? [[String: Any]] else { continue }
                    out[k] = list.compactMap { c in
                        ((c["mainsnak"] as? [String: Any])?["datavalue"] as? [String: Any])?["value"] as? [String: Any]
                    }.compactMap { $0["id"] as? String }
                }
            }
            completion(out)
        }
    }
}
