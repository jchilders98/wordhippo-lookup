import Foundation

/// English Wiktionary etymology: API JSON → wikitext sections → clean prose.
enum EtymologyParser {
    static let apiBase = "https://en.wiktionary.org/w/api.php"
    static let pageBase = "https://en.wiktionary.org/wiki/"
    static let etymonlineBase = "https://www.etymonline.com/word/"
    static let licenseNote = "Wiktionary text is available under CC BY-SA 4.0."

    static func pageURL(title: String) -> String {
        let slug = title.replacingOccurrences(of: " ", with: "_")
        let encoded = slug.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? slug
        return pageBase + encoded
    }

    static func etymonlineURL(word: String) -> String {
        let encoded = word.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? word
        return etymonlineBase + encoded
    }

    static func apiURL(word: String) -> URL? {
        var c = URLComponents(string: apiBase)
        c?.queryItems = [
            URLQueryItem(name: "action", value: "parse"),
            URLQueryItem(name: "page", value: word),
            URLQueryItem(name: "prop", value: "wikitext"),
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "formatversion", value: "2"),
            URLQueryItem(name: "redirects", value: "1"),
        ]
        return c?.url
    }

    static func parseAPI(_ data: Data, word: String) -> EtymologyEntry {
        let lookup = EtymologyQuery.lookupWord(word)
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return empty(word: lookup, missing: true)
        }
        if obj["error"] != nil { return empty(word: lookup, missing: true) }
        guard let parse = obj["parse"] as? [String: Any] else { return empty(word: lookup, missing: true) }
        let title = (parse["title"] as? String) ?? lookup
        let wikitext: String
        if let s = parse["wikitext"] as? String {
            wikitext = s
        } else if let box = parse["wikitext"] as? [String: Any], let s = box["*"] as? String {
            wikitext = s
        } else {
            return empty(word: lookup, missing: true)
        }
        return parseWikitext(wikitext, word: lookup, title: title)
    }

    static func parseWikitext(_ wikitext: String, word: String, title: String? = nil) -> EtymologyEntry {
        let lookup = EtymologyQuery.lookupWord(word)
        let pageTitle = title ?? lookup
        let english = englishSection(wikitext)
        let blocks = etymologyBlocks(english)
        var senses: [EtymologySense] = []
        for b in blocks {
            let cleaned = clean(b.body)
            guard !cleaned.text.isEmpty else { continue }
            senses.append(EtymologySense(
                heading: b.heading,
                origin: cleaned.origin,
                text: cleaned.text,
                firstAttested: cleaned.firstAttested
            ))
        }
        return EtymologyEntry(
            word: lookup,
            title: pageTitle,
            senses: senses,
            wiktionaryURL: pageURL(title: pageTitle),
            etymonlineURL: etymonlineURL(word: lookup),
            missing: senses.isEmpty
        )
    }

    static func empty(word: String, missing: Bool) -> EtymologyEntry {
        let lookup = EtymologyQuery.lookupWord(word)
        return EtymologyEntry(
            word: lookup, title: lookup, senses: [],
            wiktionaryURL: pageURL(title: lookup),
            etymonlineURL: etymonlineURL(word: lookup),
            missing: missing
        )
    }

    // MARK: Sections

    static func englishSection(_ wikitext: String) -> String {
        let lines = wikitext.components(separatedBy: "\n")
        var start: Int?
        for (i, line) in lines.enumerated() {
            if line.trimmingCharacters(in: .whitespaces) == "==English==" { start = i + 1; break }
        }
        guard let s = start else { return "" }
        var end = lines.count
        for i in s..<lines.count {
            let t = lines[i].trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("=="), !t.hasPrefix("==="), t.hasSuffix("==") { end = i; break }
        }
        return lines[s..<end].joined(separator: "\n")
    }

    static func etymologyBlocks(_ english: String) -> [(heading: String, body: String)] {
        let lines = english.components(separatedBy: "\n")
        var out: [(String, String)] = []
        var i = 0
        while i < lines.count {
            let t = lines[i].trimmingCharacters(in: .whitespaces)
            if let heading = etymologyHeading(t) {
                var body: [String] = []
                i += 1
                while i < lines.count {
                    let n = lines[i].trimmingCharacters(in: .whitespaces)
                    if headingLevel(n) > 0 { break }
                    body.append(lines[i])
                    i += 1
                }
                out.append((heading, body.joined(separator: "\n")))
                continue
            }
            i += 1
        }
        return out
    }

    private static func etymologyHeading(_ line: String) -> String? {
        let level = headingLevel(line)
        guard level >= 3 else { return nil }
        let inner = line.dropFirst(level).dropLast(level).trimmingCharacters(in: .whitespaces)
        if inner == "Etymology" || inner.hasPrefix("Etymology ") { return inner }
        return nil
    }

    private static func headingLevel(_ line: String) -> Int {
        guard line.hasPrefix("="), line.hasSuffix("=") else { return 0 }
        var n = 0
        for c in line { if c == "=" { n += 1 } else { break } }
        var m = 0
        for c in line.reversed() { if c == "=" { m += 1 } else { break } }
        let lv = min(n, m)
        return lv >= 2 ? lv : 0
    }

    // MARK: Cleanup

    static func clean(_ raw: String) -> (text: String, origin: String, firstAttested: String?) {
        var s = raw
        s = stripFilesAndRefs(s)
        let origins = originBits(s)
        s = expandTemplates(s)
        s = expandLinks(s)
        s = s.replacingOccurrences(of: "'''", with: "")
        s = s.replacingOccurrences(of: "''", with: "")
        s = s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\.\s*\."#, with: ".", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\s+,"#, with: ",", options: .regularExpression)
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        let attested = firstAttested(in: s)
        let origin = origins.prefix(6).joined(separator: " · ")
        return (s, origin, attested)
    }

    private static func stripFilesAndRefs(_ raw: String) -> String {
        var s = raw
        s = s.replacingOccurrences(of: #"\[\[(?:File|Image):[^\]]*\]\]"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"<ref[^>]*>.*?</ref>"#, with: "", options: [.regularExpression])
        s = s.replacingOccurrences(of: #"<ref[^/]*/>"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"<!--.*?-->"#, with: "", options: .regularExpression)
        return s
    }

    private static func originBits(_ raw: String) -> [String] {
        var bits: [String] = []
        var seen = Set<String>()
        for tmpl in templatesInOrder(raw) {
            let parsed = splitTemplate(tmpl)
            guard let bit = originBit(parsed) else { continue }
            let key = bit.lowercased()
            if seen.insert(key).inserted { bits.append(bit) }
        }
        return bits
    }

    /// Top-level templates in document order, including nested ones after their parent.
    private static func templatesInOrder(_ raw: String) -> [String] {
        var out: [String] = []
        var i = raw.startIndex
        while i < raw.endIndex {
            if let open = raw[i...].range(of: "{{") {
                i = open.lowerBound
                if let close = matchingClose(raw, from: i) {
                    let tmpl = String(raw[i..<close])
                    out.append(tmpl)
                    let innerStart = raw.index(i, offsetBy: 2)
                    let innerEnd = raw.index(close, offsetBy: -2)
                    if innerStart < innerEnd {
                        out.append(contentsOf: templatesInOrder(String(raw[innerStart..<innerEnd])))
                    }
                    i = close
                    continue
                }
            }
            break
        }
        return out
    }

    private static func matchingClose(_ s: String, from open: String.Index) -> String.Index? {
        var depth = 0
        var i = open
        while i < s.endIndex {
            let next = s.index(after: i)
            if next < s.endIndex, s[i] == "{", s[next] == "{" {
                depth += 1
                i = s.index(i, offsetBy: 2)
                continue
            }
            if next < s.endIndex, s[i] == "}", s[next] == "}" {
                depth -= 1
                i = s.index(i, offsetBy: 2)
                if depth == 0 { return i }
                continue
            }
            i = next
        }
        return nil
    }

    private static func originBit(_ t: (name: String, pos: [String], named: [String: String])) -> String? {
        let name = t.name.lowercased()
        switch name {
        case "inh", "inh+", "der", "der+", "bor", "bor+", "uder", "ubor", "lbor", "obor", "sl", "calque", "cal":
            guard t.pos.count >= 3 else { return languageName(t.pos.count >= 2 ? t.pos[1] : "") }
            let lang = languageName(t.pos[1])
            let term = t.pos[2]
            if term.isEmpty || term == "-" { return lang }
            return lang.isEmpty ? term : "\(lang) \(term)"
        case "root":
            guard t.pos.count >= 3 else { return nil }
            return "\(languageName(t.pos[1])) \(t.pos[2])"
        case "m", "l", "mention", "link", "cog", "cognate":
            guard t.pos.count >= 2 else { return nil }
            let lang = t.pos[0]
            if lang == "en" { return nil }
            let term = t.pos[1]
            let label = languageName(lang)
            return label.isEmpty ? term : "\(label) \(term)"
        default:
            return nil
        }
    }

    static func expandTemplates(_ raw: String) -> String {
        var s = raw
        // Innermost templates first so nested glosses resolve.
        var guardCount = 0
        while let r = innermostTemplate(s), guardCount < 400 {
            guardCount += 1
            let rendered = renderTemplate(String(s[r]))
            s.replaceSubrange(r, with: rendered)
        }
        return s
    }

    private static func innermostTemplate(_ s: String) -> Range<String.Index>? {
        var depth = 0
        var start: String.Index?
        var i = s.startIndex
        while i < s.endIndex {
            let next = s.index(after: i)
            if next < s.endIndex, s[i] == "{", s[next] == "{" {
                depth += 1
                start = i
                i = s.index(i, offsetBy: 2)
                continue
            }
            if next < s.endIndex, s[i] == "}", s[next] == "}", depth > 0 {
                if let st = start {
                    return st..<s.index(i, offsetBy: 2)
                }
                depth -= 1
                i = s.index(i, offsetBy: 2)
                continue
            }
            i = next
        }
        return nil
    }

    private static func templates(in raw: String) -> [String] {
        var s = raw
        var out: [String] = []
        var guardCount = 0
        while let r = innermostTemplate(s), guardCount < 400 {
            guardCount += 1
            out.append(String(s[r]))
            s.replaceSubrange(r, with: " ")
        }
        return out
    }

    private static func splitTemplate(_ raw: String) -> (name: String, pos: [String], named: [String: String]) {
        var inner = raw
        if inner.hasPrefix("{{") { inner.removeFirst(2) }
        if inner.hasSuffix("}}") { inner.removeLast(2) }
        let parts = splitPipes(inner)
        let name = (parts.first ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var pos: [String] = []
        var named: [String: String] = [:]
        for p in parts.dropFirst() {
            if let eq = p.firstIndex(of: "=") {
                let key = String(p[..<eq]).trimmingCharacters(in: .whitespaces)
                let val = String(p[p.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
                if !key.isEmpty, key.range(of: #"^[A-Za-z][A-Za-z0-9_-]*$"#, options: .regularExpression) != nil {
                    named[key] = val
                    continue
                }
            }
            pos.append(p.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return (name, pos, named)
    }

    private static func splitPipes(_ s: String) -> [String] {
        var parts: [String] = []
        var cur = ""
        var depthT = 0
        var depthL = 0
        var i = s.startIndex
        while i < s.endIndex {
            let next = s.index(after: i)
            if next < s.endIndex, s[i] == "{", s[next] == "{" { depthT += 1; cur += "{{"; i = s.index(i, offsetBy: 2); continue }
            if next < s.endIndex, s[i] == "}", s[next] == "}", depthT > 0 { depthT -= 1; cur += "}}"; i = s.index(i, offsetBy: 2); continue }
            if next < s.endIndex, s[i] == "[", s[next] == "[" { depthL += 1; cur += "[["; i = s.index(i, offsetBy: 2); continue }
            if next < s.endIndex, s[i] == "]", s[next] == "]", depthL > 0 { depthL -= 1; cur += "]]"; i = s.index(i, offsetBy: 2); continue }
            if s[i] == "|", depthT == 0, depthL == 0 {
                parts.append(cur); cur = ""
            } else {
                cur.append(s[i])
            }
            i = next
        }
        parts.append(cur)
        return parts
    }

    private static func renderTemplate(_ raw: String) -> String {
        let t = splitTemplate(raw)
        let name = t.name.lowercased()
        let gloss = glossText(t)
        switch name {
        case "inh", "der", "bor", "uder", "ubor", "lbor", "obor", "sl":
            return mentionPhrase(t, gloss: gloss, prefix: "")
        case "inh+":
            return mentionPhrase(t, gloss: gloss, prefix: "Inherited from ")
        case "bor+", "ubor+":
            return mentionPhrase(t, gloss: gloss, prefix: "Borrowed from ")
        case "der+", "uder+":
            return mentionPhrase(t, gloss: gloss, prefix: "Derived from ")
        case "calque", "cal", "calque+":
            let body = mentionPhrase(t, gloss: gloss, prefix: "")
            return body.isEmpty ? "" : "calque of \(body)"
        case "m", "m+", "mention", "l", "l+", "link", "cog", "cognate":
            return mentionTerm(t, gloss: gloss)
        case "root":
            guard t.pos.count >= 3 else { return "" }
            return "From \(languageName(t.pos[1])) \(t.pos[2])."
        case "af", "affix", "prefix", "suffix", "confix", "compound", "com", "blend", "univerbation":
            let bits = t.pos.dropFirst().filter { !$0.isEmpty && $0 != "-" }
            return bits.joined(separator: " + ")
        case "etydate", "defdate":
            let d = t.pos.dropFirst().first ?? t.named["1"] ?? ""
            return d.isEmpty ? "" : d
        case "w", "wikipedia", "lw":
            if t.pos.count >= 2, !t.pos[1].isEmpty { return t.pos[1] }
            return t.pos.first ?? ""
        case "gloss", "gl", "q", "qual", "qualifier", "i", "sense", "lb", "lbl", "label", "tlb":
            let g = gloss.isEmpty ? t.pos.filter { $0 != "en" }.joined(separator: ", ") : gloss
            return g.isEmpty ? "" : "(\(g))"
        case "doublet":
            let bits = t.pos.dropFirst().filter { !$0.isEmpty }
            return bits.isEmpty ? "" : "Doublet of \(bits.joined(separator: ", "))."
        case "senseno", "etymon", "ety", "etymid", "wp", "pedia", "c", "topics", "cln", "attention", "rfv-etym", "rfe":
            return ""
        case "ncog":
            return mentionTerm(t, gloss: gloss)
        default:
            if name.hasPrefix("cite") || name.hasPrefix("quote") || name.hasPrefix("RQ:") { return "" }
            return ""
        }
    }

    private static func mentionPhrase(_ t: (name: String, pos: [String], named: [String: String]), gloss: String, prefix: String) -> String {
        guard t.pos.count >= 2 else { return "" }
        let lang = languageName(t.pos[1])
        let term = t.pos.count >= 3 ? t.pos[2] : ""
        var out = prefix
        if !lang.isEmpty { out += lang }
        if !term.isEmpty, term != "-" {
            if !out.isEmpty, !out.hasSuffix(" ") { out += " " }
            out += term
        }
        if !gloss.isEmpty { out += " “\(gloss)”" }
        return out
    }

    private static func mentionTerm(_ t: (name: String, pos: [String], named: [String: String]), gloss: String) -> String {
        guard t.pos.count >= 2 else { return t.pos.last ?? "" }
        let lang = t.pos[0]
        let term = t.pos[1]
        var out = ""
        if lang != "en", !lang.isEmpty {
            let label = languageName(lang)
            if !label.isEmpty { out = label + " " }
        }
        out += term
        if !gloss.isEmpty { out += " “\(gloss)”" }
        return out
    }

    private static func glossText(_ t: (name: String, pos: [String], named: [String: String])) -> String {
        if let g = t.named["t"] ?? t.named["gloss"] ?? t.named["4"], !g.isEmpty { return stripWiki(g) }
        // {{m|la|sal||salt}} leaves an empty positional before the gloss.
        if t.pos.count >= 4 {
            let last = t.pos[t.pos.count - 1]
            if !last.isEmpty, !isGender(last) { return stripWiki(last) }
        }
        if t.pos.count == 3, t.name.lowercased() != "inh", t.name.lowercased() != "der" {
            // not a gloss
        }
        return ""
    }

    private static func isGender(_ s: String) -> Bool {
        return ["m", "f", "n", "c", "m-p", "f-p", "n-p"].contains(s)
    }

    private static func expandLinks(_ raw: String) -> String {
        var s = raw
        s = s.replacingOccurrences(of: #"\[\[([^|\]]+)\|([^\]]+)\]\]"#, with: "$2", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\[\[([^\]]+)\]\]"#, with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\[https?://[^\]\s]+\s+([^\]]+)\]"#, with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\[https?://[^\]\s]+\]"#, with: "", options: .regularExpression)
        return s
    }

    private static func stripWiki(_ s: String) -> String {
        return expandLinks(s).replacingOccurrences(of: "'''", with: "").replacingOccurrences(of: "''", with: "")
    }

    private static func firstAttested(in text: String) -> String? {
        let patterns = [
            #"(?i)first attested(?:\s+in|\s+from)?\s+([^.;]+)"#,
            #"(?i)attested (?:since|from|in)\s+([^.;]+)"#,
            #"(?i)in use since\s+([^.;]+)"#,
        ]
        for p in patterns {
            if let r = text.range(of: p, options: .regularExpression) {
                let hit = String(text[r]).trimmingCharacters(in: .whitespacesAndNewlines)
                if hit.count <= 80 { return hit.prefix(1).uppercased() + hit.dropFirst() }
            }
        }
        return nil
    }

    static func languageName(_ code: String) -> String {
        let c = code.trimmingCharacters(in: .whitespacesAndNewlines)
        if c.isEmpty { return "" }
        return languages[c] ?? c
    }

    private static let languages: [String: String] = [
        "en": "English", "enm": "Middle English", "ang": "Old English",
        "fro": "Old French", "frm": "Middle French", "fr": "French", "xno": "Anglo-Norman", "nrf": "Norman",
        "la": "Latin", "la-lat": "Late Latin", "la-med": "Medieval Latin", "la-vul": "Vulgar Latin", "la-new": "New Latin",
        "it": "Italian", "es": "Spanish", "pt": "Portuguese", "ca": "Catalan",
        "de": "German", "nl": "Dutch", "dum": "Middle Dutch", "odt": "Old Dutch",
        "grc": "Ancient Greek", "el": "Greek",
        "gem-pro": "Proto-Germanic", "gmw-pro": "Proto-West Germanic", "ine-pro": "Proto-Indo-European",
        "gem": "Germanic", "lng": "Lombardic", "frk": "Frankish",
        "non": "Old Norse", "no": "Norwegian", "nb": "Norwegian Bokmål", "nn": "Norwegian Nynorsk",
        "sv": "Swedish", "da": "Danish", "is": "Icelandic",
        "got": "Gothic", "osx": "Old Saxon", "goh": "Old High German", "gmh": "Middle High German",
        "ar": "Arabic", "he": "Hebrew", "fa": "Persian", "sa": "Sanskrit", "hi": "Hindi",
        "zh": "Chinese", "ja": "Japanese", "ko": "Korean",
        "ru": "Russian", "pl": "Polish", "cs": "Czech",
        "cel-pro": "Proto-Celtic", "sga": "Old Irish", "ga": "Irish", "cy": "Welsh",
        "egy": "Egyptian", "cop": "Coptic",
        "trk-pro": "Proto-Turkic", "tr": "Turkish",
        "urj-pro": "Proto-Uralic",
    ]
}
