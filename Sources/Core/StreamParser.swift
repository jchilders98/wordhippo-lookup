import Foundation

/// Incremental parser for wordhippo.com result pages.
///
/// The page is ~250 KB–1.2 MB of HTML, of which the first ~200 KB (inline CSS, search menus) is
/// useless to us. Network chunks are fed in as raw bytes; every time a complete token is available
/// (a section header, a description, ONE word chip, one definition, one sentence) it is emitted
/// immediately, so the UI can show the first synonyms as soon as the first chunk that contains
/// them lands — long before the page finishes downloading.
///
/// Works on bytes (no UTF-8 boundary problems when a chunk splits a multi-byte character) and
/// caches marker positions so each byte is scanned a bounded number of times.
final class ResultStreamParser {
    let tab: LookupTab
    private let maxWords: Int
    private let maxSentences = 30
    private let maxDefinitions = 40

    private(set) var finished = false

    private var bytes: [UInt8] = []
    private var pos = 0
    private var started = false
    private var wordCount = 0
    private var sentenceCount = 0
    private var definitionCount = 0

    private enum Kind { case wordType, defType, desc, example, word, defItem, sentence, end }

    private struct Marker {
        let needle: [UInt8]
        let kind: Kind
        var hit: Int? = nil      // absolute index in `bytes` of next occurrence, if known
        var scanned: Int = 0     // bytes[..<scanned] known to hold no occurrence at/after `hit`-search start
    }

    private var markers: [Marker]
    private static let startNeedle = Array("id=\"titleHeader\"".utf8)
    private static let gt = Array(">".utf8)
    private static let lt = Array("<".utf8)
    private static let closeDiv = Array("</div>".utf8)
    private static let closeLi = Array("</li>".utf8)
    private static let closeTd = Array("</td>".utf8)

    init(tab: LookupTab) {
        self.tab = tab
        // Rhymes pages repeat ~7,700 words per syllable filter, so stop at 500. Synonyms/antonyms are
        // NOT capped: a fixed cap (formerly 1,200) cut long pages mid-way through the first part of
        // speech (e.g. "dying" lost its later adjective groups plus all noun and verb sections).
        // Those tabs end at the page's own end markers (search-again / recommended words).
        self.maxWords = (tab == .rhymes) ? 500 : Int.max
        func m(_ s: String, _ k: Kind) -> Marker { return Marker(needle: Array(s.utf8), kind: k) }
        let ends = [m("id=\"recommendedwords\"", .end),
                    m("id=\"searchagaincontainer\"", .end),
                    m("<div id=\"fictishpromo\"", .end)]
        switch tab {
        case .synonyms, .antonyms, .rhymes:
            markers = [m("<div class=\"wordtype\"", .wordType),
                       m("<div class=\"tabdesc\"", .desc),
                       m("<div class=\"tabexample\"", .example),
                       m("<div class=\"wb\"", .word)] + ends
        case .meaning:
            markers = [m("<div class=\"defv2wordtype\"", .defType),
                       m("<li>", .defItem),
                       m("<li ", .defItem)] + ends
        case .sentences:
            markers = [m("<div class=\"wordtype\"", .wordType),
                       m("<td id=\"exv2st", .sentence)] + ends
        }
    }

    /// Feed the next network chunk. Returns events that became complete because of it.
    func feed(_ data: Data) -> [ResultEvent] {
        guard !finished else { return [] }
        bytes.append(contentsOf: data)
        var out: [ResultEvent] = []

        if !started {
            if let idx = indexOf(Self.startNeedle, from: 0) {
                pos = idx + Self.startNeedle.count
                started = true
            } else {
                // Keep only a tail that could hold a split start marker.
                let keep = Self.startNeedle.count
                if bytes.count > keep { bytes.removeSubrange(0..<(bytes.count - keep)) }
                return out
            }
        }
        while !finished {
            if !step(&out) { break }
        }
        compact()
        return out
    }

    // MARK: stepping

    private func step(_ out: inout [ResultEvent]) -> Bool {
        var bestIdx = -1
        var bestPos = Int.max
        for i in markers.indices {
            refresh(i)
            if let h = markers[i].hit, h < bestPos { bestPos = h; bestIdx = i }
        }
        guard bestIdx >= 0 else { return false }

        let kind = markers[bestIdx].kind
        let start = bestPos
        let afterMarker = start + markers[bestIdx].needle.count
        pos = start   // everything before the marker is junk

        switch kind {
        case .end:
            finish()
            return false

        case .wordType, .defType:
            guard let gt = indexOf(Self.gt, from: afterMarker) else { return false }
            guard let lt = indexOf(Self.lt, from: gt + 1) else { return false }
            let openTag = string(start, gt)
            if kind == .wordType && openTag.contains("display:none") {   // rhymes: hidden per-syllable duplicates
                finish()
                return false
            }
            let title = WordUtil.plainText(fromHTML: string(gt + 1, lt))
            pos = lt
            if !title.isEmpty { out.append(.section(title)) }
            return true

        case .desc, .example:
            guard let gt = indexOf(Self.gt, from: afterMarker) else { return false }
            guard let close = indexOf(Self.closeDiv, from: gt + 1) else { return false }
            let text = WordUtil.plainText(fromHTML: string(gt + 1, close))
            pos = close + Self.closeDiv.count
            if !text.isEmpty { out.append(kind == .desc ? .desc(text) : .example(text)) }
            return true

        case .word:
            guard let gt = indexOf(Self.gt, from: afterMarker) else { return false }
            guard let close = indexOf(Self.closeDiv, from: gt + 1) else { return false }
            let openTag = string(start, gt)
            let inner = string(gt + 1, close)
            pos = close + Self.closeDiv.count
            let text = WordUtil.plainText(fromHTML: inner)
            if !text.isEmpty {
                var lookup = text
                if let href = WordUtil.attribute("href", inTag: inner),
                   let w = WordUtil.lookupWord(fromHref: href) { lookup = w }
                out.append(.word(text: text, lookup: lookup, more: openTag.contains("id=\"wd-")))
                wordCount += 1
                if wordCount >= maxWords { finish() }
            }
            return true

        case .defItem:
            guard let gt = indexOf(Self.gt, from: start) else { return false }
            guard let close = indexOf(Self.closeLi, from: gt + 1) else { return false }
            let html = WordUtil.sanitizeInline(string(gt + 1, close))
            pos = close + Self.closeLi.count
            if !html.isEmpty {
                out.append(.definition(html))
                definitionCount += 1
                if definitionCount >= maxDefinitions { finish() }
            }
            return true

        case .sentence:
            guard let gt = indexOf(Self.gt, from: afterMarker) else { return false }
            guard let close = indexOf(Self.closeTd, from: gt + 1) else { return false }
            let html = WordUtil.sanitizeInline(string(gt + 1, close))
            pos = close + Self.closeTd.count
            if !html.isEmpty {
                out.append(.sentence(html))
                sentenceCount += 1
                if sentenceCount >= maxSentences { finish() }
            }
            return true
        }
    }

    private func finish() {
        finished = true
        bytes = []
        pos = 0
    }

    // MARK: marker cache

    private func refresh(_ i: Int) {
        if let h = markers[i].hit, h >= pos { return }
        let n = markers[i].needle
        let from = max(pos, markers[i].scanned - n.count + 1)
        if let h = indexOf(n, from: from) {
            markers[i].hit = h
            markers[i].scanned = h
        } else {
            markers[i].hit = nil
            markers[i].scanned = bytes.count
        }
    }

    private func compact() {
        guard !finished, pos > 32_768 else { return }
        let drop = pos
        bytes.removeSubrange(0..<drop)
        pos = 0
        for i in markers.indices {
            if let h = markers[i].hit { markers[i].hit = (h >= drop) ? h - drop : nil }
            markers[i].scanned = max(0, markers[i].scanned - drop)
        }
    }

    // MARK: byte helpers

    private func string(_ a: Int, _ b: Int) -> String {
        return String(decoding: bytes[a..<b], as: UTF8.self)
    }

    private func indexOf(_ needle: [UInt8], from: Int) -> Int? {
        let count = bytes.count
        let m = needle.count
        guard m > 0, from >= 0, count - from >= m else { return nil }
        let last = count - m
        let first = needle[0]
        return bytes.withUnsafeBufferPointer { p -> Int? in
            var i = from
            while i <= last {
                if p[i] == first {
                    var j = 1
                    while j < m && p[i + j] == needle[j] { j += 1 }
                    if j == m { return i }
                }
                i += 1
            }
            return nil
        }
    }
}
