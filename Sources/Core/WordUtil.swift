import Foundation

/// Pure-Foundation helpers (compiled and unit-tested on Linux as well as macOS).
enum WordUtil {

    // MARK: Selection -> word

    /// Cleans a raw selection into the string we look up. Whole phrases up to 3 words are kept
    /// ("up to snuff"); anything longer (a sentence was selected) falls back to its first word.
    static func normalize(_ raw: String) -> String {
        let junk = CharacterSet.whitespacesAndNewlines
            .union(.punctuationCharacters)
            .union(.symbols)
        let trimmed = raw.trimmingCharacters(in: junk)
        let tokens = trimmed.split(whereSeparator: { $0.isWhitespace || $0.isNewline })
            .map { String($0).trimmingCharacters(in: junk) }
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return "" }
        let picked = tokens.count <= 3 ? tokens : [tokens[0]]
        let s = picked.joined(separator: " ")
        return String(s.prefix(60))
    }

    /// wordhippo slug: lowercase, spaces -> underscores, percent-encoded.
    static func slug(_ word: String) -> String {
        let s = word.lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: "_")
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-_.")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    static func url(word: String, tab: LookupTab) -> URL {
        let str = "https://www.wordhippo.com/what-is/\(tab.path)/\(slug(word)).html"
        return URL(string: str) ?? URL(string: "https://www.wordhippo.com/")!
    }

    static func cacheKey(word: String, tab: LookupTab) -> String {
        return tab.rawValue + "|" + word.lowercased()
    }

    // MARK: Case matching for Replace

    /// "Happy" -> "Joyful", "HAPPY" -> "JOYFUL", "happy" -> "joyful".
    static func matchCase(selection: String, replacement: String) -> String {
        let letters = selection.filter { $0.isLetter }
        guard !letters.isEmpty, !replacement.isEmpty else { return replacement }
        if letters.count > 1 && letters.allSatisfy({ $0.isUppercase }) {
            return replacement.uppercased()
        }
        if let first = letters.first, first.isUppercase,
           letters.dropFirst().allSatisfy({ !$0.isUppercase }) {
            return replacement.prefix(1).uppercased() + String(replacement.dropFirst())
        }
        return replacement
    }

    // MARK: href / HTML helpers

    /// "/what-is/the-meaning-of-the-word/brighten_up.html" -> "brighten up"; "joyful.html" -> "joyful".
    static func lookupWord(fromHref href: String) -> String? {
        var h = href
        if let q = h.firstIndex(where: { $0 == "?" || $0 == "#" }) { h = String(h[..<q]) }
        guard let last = h.split(separator: "/").last else { return nil }
        var name = String(last)
        if name.hasSuffix(".html") { name = String(name.dropLast(5)) }
        name = name.replacingOccurrences(of: "_", with: " ")
        name = name.removingPercentEncoding ?? name
        name = name.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name
    }

    static func attribute(_ name: String, inTag tag: String) -> String? {
        guard let r = tag.range(of: name + "=\"") else { return nil }
        let rest = tag[r.upperBound...]
        guard let end = rest.firstIndex(of: "\"") else { return nil }
        return String(rest[..<end])
    }

    static func escapeHTML(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.count)
        for c in s {
            switch c {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            default: out.append(c)
            }
        }
        return out
    }

    /// Removes every tag, decodes entities, collapses whitespace.
    static func plainText(fromHTML html: String) -> String {
        var out = ""
        var inTag = false
        for c in html {
            if c == "<" { inTag = true; continue }
            if c == ">" && inTag { inTag = false; continue }
            if !inTag { out.append(c) }
        }
        let decoded = decodeEntities(out)
        return decoded.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
    }

    private static let namedEntities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ",
        "hellip": "…", "ndash": "–", "mdash": "—", "lsquo": "‘", "rsquo": "’",
        "ldquo": "“", "rdquo": "”", "eacute": "é", "egrave": "è", "agrave": "à",
        "aacute": "á", "uuml": "ü", "ouml": "ö", "auml": "ä", "ccedil": "ç",
        "ntilde": "ñ", "iacute": "í", "oacute": "ó", "uacute": "ú", "ecirc": "ê",
        "acirc": "â", "ocirc": "ô", "icirc": "î", "ucirc": "û", "szlig": "ß",
        "copy": "©", "reg": "®", "deg": "°", "middot": "·", "bull": "•"
    ]

    static func decodeEntities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var out = ""
        var i = s.startIndex
        while i < s.endIndex {
            let c = s[i]
            if c == "&", let semi = s[i...].prefix(12).firstIndex(of: ";") {
                let name = String(s[s.index(after: i)..<semi])
                var rep: String? = nil
                if name.hasPrefix("#x") || name.hasPrefix("#X") {
                    if let v = UInt32(name.dropFirst(2), radix: 16), let u = Unicode.Scalar(v) { rep = String(Character(u)) }
                } else if name.hasPrefix("#") {
                    if let v = UInt32(name.dropFirst(1)), let u = Unicode.Scalar(v) { rep = String(Character(u)) }
                } else {
                    rep = namedEntities[name]
                }
                if let rep = rep {
                    out += rep
                    i = s.index(after: semi)
                    continue
                }
            }
            out.append(c)
            i = s.index(after: i)
        }
        return out
    }

    /// Keeps only <b>/<i> and wordhippo cross-links (rewritten to <a class="wl" data-w="...">);
    /// everything else is stripped and text is HTML-escaped. Output is safe to assign to innerHTML.
    static func sanitizeInline(_ html: String) -> String {
        var out = ""
        var text = ""
        var aOpen = false

        func flushText() {
            if !text.isEmpty {
                out += escapeHTML(decodeEntities(text))
                text = ""
            }
        }
        func handle(tag: String) {
            let isClose = tag.hasPrefix("/")
            let body = isClose ? String(tag.dropFirst()) : tag
            let name = body.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" || $0 == "/" })
                .first.map { $0.lowercased() } ?? ""
            switch name {
            case "b", "strong":
                out += isClose ? "</b>" : "<b>"
            case "i", "em":
                out += isClose ? "</i>" : "<i>"
            case "a":
                if isClose {
                    if aOpen { out += "</a>"; aOpen = false }
                } else if !aOpen, let href = attribute("href", inTag: tag),
                          let w = lookupWord(fromHref: href) {
                    out += "<a class=\"wl\" data-w=\"\(escapeHTML(w))\">"
                    aOpen = true
                }
            default:
                break
            }
        }

        var i = html.startIndex
        while i < html.endIndex {
            let c = html[i]
            if c == "<", let gt = html[i...].firstIndex(of: ">") {
                flushText()
                handle(tag: String(html[html.index(after: i)..<gt]))
                i = html.index(after: gt)
            } else {
                text.append(c)
                i = html.index(after: i)
            }
        }
        flushText()
        if aOpen { out += "</a>" }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
