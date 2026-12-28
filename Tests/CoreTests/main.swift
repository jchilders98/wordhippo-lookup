import Foundation

// Linux/macOS test harness for the Foundation-only core:
//   swiftc Sources/Core/*.swift Tests/CoreTests/main.swift -o /tmp/coretests && /tmp/coretests fixtures
var failures = 0
func check(_ cond: Bool, _ msg: String) {
    if cond { print("  ok   \(msg)") } else { print("  FAIL \(msg)"); failures += 1 }
}

let dir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "fixtures"

func parse(_ file: String, tab: LookupTab, chunk: Int) -> [ResultEvent] {
    let data = try! Data(contentsOf: URL(fileURLWithPath: "\(dir)/\(file)"))
    let p = ResultStreamParser(tab: tab)
    var out: [ResultEvent] = []
    var i = 0
    while i < data.count && !p.finished {
        let j = min(i + chunk, data.count)
        out += p.feed(data.subdata(in: i..<j))
        i = j
    }
    return out
}

func words(_ evs: [ResultEvent]) -> [String] {
    return evs.compactMap { if case .word(let t, _, _) = $0 { return t } else { return nil } }
}

let cases: [(String, LookupTab)] = [
    ("wh_another-word-for_happy.html", .synonyms),
    ("wh_the-opposite-of_happy.html", .antonyms),
    ("wh_the-meaning-of-the-word_happy.html", .meaning),
    ("wh_words-that-rhyme-with_happy.html", .rhymes),
]
for (file, tab) in cases {
    print("== \(file)")
    let whole = parse(file, tab: tab, chunk: Int.max / 2)
    for chunk in [1, 7, 1500, 16384, 65536] {
        let c = parse(file, tab: tab, chunk: chunk)
        check(c == whole, "chunk=\(chunk) identical to whole-file parse (\(c.count) events)")
    }
    check(!whole.isEmpty, "has events")
    var secs: [String] = []
    for e in whole { if case .section(let s) = e { secs.append(s) } }
    print("  sections: \(secs.prefix(8)) (\(secs.count))")
    switch tab {
    case .synonyms:
        let w = words(whole)
        check(w.starts(with: ["joyful", "merry", "cheerful"]), "first synonyms joyful, merry, cheerful (got \(w.prefix(3)))")
        check(w.contains("up to snuff"), "multi-word synonym 'up to snuff' present")
        check(whole.contains(.word(text: "OK", lookup: "ok", more: true)), "OK -> lookup 'ok', flagged more")
        check(whole.contains(.word(text: "up to snuff", lookup: "up to snuff", more: true)), "up_to_snuff slug decoded")
        check(whole.contains(where: { if case .desc(let d) = $0 { return d.hasPrefix("Experiencing a feeling") } else { return false } }), "sense description")
        check(!w.contains("happily"), "recommended-words block not leaked")
        print("  words=\(w.count)")
    case .antonyms:
        check(words(whole).starts(with: ["melancholy", "miserable", "sad"]), "first antonyms")
    case .meaning:
        let defs = whole.compactMap { e -> String? in if case .definition(let h) = e { return h } else { return nil } }
        check(defs.count >= 8, "definitions parsed (\(defs.count))")
        check(defs[0].contains("<a class=\"wl\" data-w=\"feeling\">feeling</a>"), "definition cross-links rewritten")
        check(defs[0].contains("data-w=\"arise\">arising</a>"), "link text vs lookup differ (arising -> arise)")
        check(defs.contains(where: { $0.contains("brighten up") }), "underscore slug decoded")
        check(!defs.joined().contains("<span") && !defs.joined().contains("rel="), "no stray tags")
        print("  first def: \(defs[0].prefix(160))")
    case .rhymes:
        let w = words(whole)
        check(w.count == 500, "rhymes capped at 500 words (got \(w.count))")
        check(w.starts(with: ["snappy", "scrappy"]), "first rhymes")
    default: break
    }
}

print("== dying (regression: synonyms must not stop at the old 1,200-word cap)")
if FileManager.default.fileExists(atPath: "\(dir)/wh_another-word-for_dying.html") {
    let whole = parse("wh_another-word-for_dying.html", tab: .synonyms, chunk: Int.max / 2)
    for chunk in [7, 16384] {
        check(parse("wh_another-word-for_dying.html", tab: .synonyms, chunk: chunk) == whole, "chunk=\(chunk) identical to whole-file parse (\(whole.count) events)")
    }
    // (part of speech, sense description) for each group, in page order
    var groups: [(String, String)] = []
    for e in whole {
        switch e {
        case .section(let s): groups.append((s, ""))
        case .desc(let d): if !groups.isEmpty { groups[groups.count - 1].1 = d }
        default: break
        }
    }
    var order: [String] = []
    for g in groups where order.last != g.0 { order.append(g.0) }
    let adj = groups.filter { $0.0 == "Adjective" }.count
    let noun = groups.filter { $0.0 == "Noun" }.count
    let verb = groups.filter { $0.0 == "Verb" }.count
    check(order == ["Adjective", "Noun", "Verb"], "parts of speech in page order Adjective, Noun, Verb (got \(order))")
    check(adj == 9, "all 9 adjective groups (got \(adj))")
    check(noun == 4, "all 4 noun groups (got \(noun))")
    check(verb == 6, "all 6 verb groups (got \(verb))")
    check(groups.contains { $0.1.hasPrefix("In a dilapidated") }, "adjective group after 'Weak or lacking in strength' present")
    check(groups.contains { $0.0 == "Noun" && $0.1.hasPrefix("The act or fact of losing") }, "first noun group present")
    check(groups.contains { $0.0 == "Verb" && $0.1.hasPrefix("Present participle for to die") }, "first verb group present")
    let w = words(whole)
    check(w.count == 2047, "all 2,047 synonym chips parsed (got \(w.count))")
    check(!groups.contains { $0.0.hasPrefix("Nearby") }, "footer 'Nearby Words' block not leaked")
    print("  groups=\(groups.count) words=\(w.count)")
} else {
    check(false, "fixture wh_another-word-for_dying.html missing")
}

print("== sentences (live fixture fetched separately)")
if FileManager.default.fileExists(atPath: "\(dir)/wh_sentences-with-the-word_happy.html") {
    let s = parse("wh_sentences-with-the-word_happy.html", tab: .sentences, chunk: 4096)
    let n = s.filter { if case .sentence = $0 { return true } else { return false } }.count
    check(n >= 5, "sentences parsed (\(n))")
    if let f = s.first(where: { if case .sentence = $0 { return true } else { return false } }) { print("  \(f)") }
}

print("== WordUtil")
check(WordUtil.normalize("  “Happy,” ") == "Happy", "normalize strips quotes/punct")
check(WordUtil.normalize("up to snuff.") == "up to snuff", "normalize keeps short phrase")
check(WordUtil.normalize("The quick brown fox jumps") == "The", "normalize long selection -> first word")
check(WordUtil.normalize("don't") == "don't", "normalize keeps apostrophe")
check(WordUtil.normalize("  \n ") == "", "normalize empty")
check(WordUtil.slug("Up To Snuff") == "up_to_snuff", "slug phrase")
check(WordUtil.url(word: "happy", tab: .antonyms).absoluteString == "https://www.wordhippo.com/what-is/the-opposite-of/happy.html", "url antonyms")
check(WordUtil.url(word: "naïve", tab: .meaning).absoluteString == "https://www.wordhippo.com/what-is/the-meaning-of-the-word/na%C3%AFve.html", "url encodes non-ascii")
check(WordUtil.matchCase(selection: "Happy", replacement: "joyful") == "Joyful", "case: Capitalized")
check(WordUtil.matchCase(selection: "HAPPY", replacement: "joyful") == "JOYFUL", "case: UPPER")
check(WordUtil.matchCase(selection: "happy", replacement: "OK") == "OK", "case: lower keeps replacement")
check(WordUtil.matchCase(selection: "A", replacement: "the") == "The", "case: single capital letter")
check(WordUtil.decodeEntities("&#8220;hi&#8221; &amp; &hellip;") == "“hi” & …", "entities")
check(WordUtil.sanitizeInline("<script>x</script><b>a</b> &lt;") == "x<b>a</b> &lt;", "sanitize drops script tag, escapes text")

let cacheDir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("whtest-\(getpid())")
let c1 = ResultCache(directory: cacheDir)
c1.put("synonyms|happy", events: [.section("A"), .word(text: "x", lookup: "x", more: false)])
Thread.sleep(forTimeInterval: 2.0)
let c2 = ResultCache(directory: cacheDir)
check(c2.get("synonyms|happy")?.events.count == 2, "cache persists + decodes enum Codable")
try? FileManager.default.removeItem(at: cacheDir)

print("== ReferenceQuery / HistoryRouting")
check(ReferenceQuery.matchExpression("Happy") == "\"happy\"*", "prefix match expression")
check(ReferenceQuery.matchExpression("up to snuff") == "\"up\"* \"to\"* \"snuff\"*", "multi-word prefix")
check(ReferenceQuery.matchExpression("  ") == "", "empty query")
check(LookupTab(rawValue: "quotes") == nil, "LookupTab stays WordHippo-only")
check(ReferenceTab.etymology.title == "Etymology" && ReferenceTab.quotes.title == "Quotes" && ReferenceTab.lore.title == "Phrase & Fable" && ReferenceTab.wikiquote.title == "Wikiquote", "compact reference tab labels")
check(ReferenceTab.lore.rawValue == "lore" && ReferenceTab.lore.sqliteKind == "lore", "Phrase & Fable keeps internal lore id and DB kind")
check(HistoryRouting.surfaceForNewLookup(detectWho: false, lastWordHippoTab: .antonyms) == .wordhippo(.antonyms), "new lookup opens WordHippo tab")
check(HistoryRouting.lastTabAfterSelecting(.reference(.quotes), currentLast: .rhymes) == .rhymes, "reference tab does not rewrite lastTab")
check(HistoryRouting.lastTabAfterSelecting(.wordhippo(.meaning), currentLast: .rhymes) == .meaning, "WordHippo tab updates lastTab")
let h1 = HistoryEntry(word: "happy", tab: .synonyms, reference: .quotes)
let h2 = HistoryEntry(word: "happy", tab: .synonyms, reference: .lore)
check(h1.surface == .reference(.quotes), "history restores Quotes")
check(HistoryRouting.shouldPush(current: h1, next: h2), "history push Quotes -> Lore")
check(!HistoryRouting.shouldPush(current: h1, next: h1), "history skips identical step")

print("== Reference card subtitles")
let bartlettBody = "O, wonderful, wonderful, and most wonderful wonderful! and yet again wonderful, and after that out of all hooping."
let bartlettTitle = "O, wonderful, wonderful, and most wonderful wonderful! and yet"
check(ReferenceCard.heading(kind: .quote, title: bartlettTitle, body: bartlettBody) == "", "quote cards omit title that prefixes the body")
check(ReferenceCard.subtitle(kind: .quote, title: bartlettTitle, body: bartlettBody, author: "WILLIAM SHAKESPEARE") == "WILLIAM SHAKESPEARE", "Bartlett subtitle is author only")
check(ReferenceCard.isDuplicateTitle(bartlettTitle, body: bartlettBody), "Bartlett title is a prefix of the quote")
check(ReferenceCard.heading(kind: .quote, title: "Happy man, happy dole.", body: "Happy man, happy dole.") == "", "quote cards omit title even when it equals the body")
check(ReferenceCard.heading(kind: .lore, title: "Labyrinth", body: "A mass of buildings or garden-walks.") == "Labyrinth", "Lore keeps headword Labyrinth")
check(ReferenceCard.subtitle(kind: .lore, title: "Laconic", body: "Very concise and pithy.", author: "E. Cobham Brewer") == "Laconic · E. Cobham Brewer", "Lore subtitle keeps headword and author")
check(ReferenceCard.heading(kind: .lore, title: "Prometheus And Pandora", body: "Before earth and sea...") == "Prometheus And Pandora", "Lore keeps Bulfinch chapter title")
check(GutenbergMarkup.stripItalics("_I would not live alway._ Oh, leave the gay and festive scenes") == "I would not live alway. Oh, leave the gay and festive scenes", "Gutenberg italics stripped from quote body")
let italicHit = ReferenceHit(id: "1", title: "x", author: "William A. Muhlenberg (1796–1877)", snippet: "festive", body: "_I would not live alway._ Oh, leave the gay and festive scenes", source: "Bartlett's Familiar Quotations (9th ed.)", sourceURL: nil)
check(!italicHit.clipboardText.contains("_"), "clipboard text has no Gutenberg underscores")

print("== Reference synonym backfill")
let exactFestive = [ReferenceHit(id: "10", title: "festive", author: "Muhlenberg", snippet: "festive", body: "Oh, leave the gay and festive scenes", source: "Bartlett", sourceURL: nil)]
let merryHits = [
    ReferenceHit(id: "10", title: "festive", author: "Muhlenberg", snippet: "festive", body: "Oh, leave the gay and festive scenes", source: "Bartlett", sourceURL: nil),
    ReferenceHit(id: "11", title: "merry", author: "Anon", snippet: "merry", body: "A merry heart goes all the day", source: "Bartlett", sourceURL: nil)
]
let jollyHits = [ReferenceHit(id: "12", title: "jolly", author: "Anon", snippet: "jolly", body: "A jolly good fellow", source: "Bartlett", sourceURL: nil)]
let merged = ReferenceBackfill.merge(exact: exactFestive, relatedBySynonym: [("merry", merryHits), ("jolly", jollyHits), ("feast", [])])
check(merged.related.map { $0.id } == ["11", "12"], "backfill dedups exact entry IDs")
check(merged.matched == ["merry", "jolly"], "related header lists only synonyms that produced hits")
check(ReferenceBackfill.relatedHeader(merged.matched) == "Related (\"merry\", \"jolly\")", "related section label")
check(ReferenceBackfill.cleanSynonyms(["merry", "jolly", "as merry as a grig", "festive"], excluding: "festive") == ["merry", "jolly"], "backfill keeps short clean synonyms")
check(exactFestive.count < ReferenceBackfill.sparseThreshold, "one festive hit is sparse enough to backfill")

print("== FTS5 sample store")
let sampleDB = NSTemporaryDirectory() + "wh-ref-\(getpid()).sqlite"
check(ReferenceSchema.writeSample(to: sampleDB), "wrote sample FTS5 db")
let store = SQLiteReferenceStore(path: sampleDB)
let happy = store.searchSync(query: "happy", kind: .quote)
check(happy.status == .ok && happy.hits.count >= 2, "happy hits quotes (\(happy.hits.count))")
check(happy.hits.contains(where: { $0.title.contains("happy few") }), "title/headword boost finds happy few")
check(happy.elapsedMs < 50, "sample query under 50ms (\(String(format: "%.2f", happy.elapsedMs)) ms)")
check(happy.hits.contains(where: { $0.snippet.contains("<mark>") }), "snippet highlights query")
let dying = store.searchSync(query: "dying", kind: .quote)
check(dying.hits.contains(where: { $0.body.lowercased().contains("dying") }), "dying matches dying")
check(!dying.hits.contains(where: { $0.body.lowercased().contains("seedy") }), "dying does not match Seedy (no Porter stem)")
let lab = store.searchSync(query: "labyr", kind: .lore)
check(lab.hits.first?.title == "Labyrinth", "prefix labyr -> Labyrinth")
let missing = SQLiteReferenceStore(path: "/tmp/does-not-exist-wh.sqlite")
check(missing.searchSync(query: "happy", kind: .quote).status == .missingDatabase, "missing DB empty state")
check(store.searchSync(query: "zzzxxyy", kind: .quote).status == .noHits, "zero hits")
store.close()
try? FileManager.default.removeItem(atPath: sampleDB)

if let prod = ProcessInfo.processInfo.environment["WORDHIPPO_REFERENCE_DB"],
   FileManager.default.fileExists(atPath: prod) {
    print("== production reference.sqlite")
    let prodStore = SQLiteReferenceStore(path: prod)
    let pq = prodStore.searchSync(query: "happy", kind: .quote)
    let pl = prodStore.searchSync(query: "labyrinth", kind: .lore)
    check(pq.status == .ok && pq.hits.count > 0, "prod quotes for happy (\(pq.hits.count) in \(String(format: "%.2f", pq.elapsedMs)) ms)")
    check(pl.status == .ok && pl.hits.contains(where: { $0.title == "Labyrinth" }), "prod lore Labyrinth")
    check(pq.elapsedMs < 10 || pq.elapsedMs < 25, "prod quote query latency \(String(format: "%.2f", pq.elapsedMs)) ms")
    prodStore.close()
}

print("== Wikiquote parser / cache / fallback")
let wqDir = dir  // fixtures folder passed on argv
if let data = try? Data(contentsOf: URL(fileURLWithPath: "\(wqDir)/wikiquote_happiness.json")) {
    let page = WikiquoteParser.parsePage(data)
    check(page.title == "Happiness", "parsed Happiness page")
    check(page.url.contains("wikiquote.org"), "page URL present")
    check(page.quotes.count >= 8, "extracted quotes (\(page.quotes.count))")
    check(page.quotes.contains(where: { $0.text.contains("subtle happiness of reading") }), "first quote text")
    check(page.quotes.contains(where: { $0.attribution.contains("Addison") }), "attribution from ** line")
    check(!page.quotes.contains(where: { $0.text.contains("File:") }), "file/thumb noise filtered")
    let hits = WikiquoteParser.hits(from: page, query: "happy")
    check(!hits.isEmpty && hits[0].source.contains("CC BY-SA"), "hits carry CC BY-SA attribution")
    check(hits[0].clipboardText.contains("Wikiquote"), "clipboard includes attribution")
} else {
    check(false, "wikiquote_happiness.json fixture missing")
}
if let data = try? Data(contentsOf: URL(fileURLWithPath: "\(wqDir)/wikiquote_search_happy.json")) {
    let titles = WikiquoteParser.parseSearch(data)
    check(titles.contains("Happiness"), "search finds Happiness")
} else {
    check(false, "wikiquote_search_happy.json missing")
}
if let data = try? Data(contentsOf: URL(fileURLWithPath: "\(wqDir)/wikiquote_missing.json")) {
    check(WikiquoteParser.parsePage(data).missing, "missing page flagged")
} else {
    check(false, "wikiquote_missing.json missing")
}

let wqCacheDir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("wqtest-\(getpid())")
let wqc = WikiquoteCache(directory: wqCacheDir, ttl: 60)
let samplePage = WikiquotePage(title: "Happiness", url: "https://en.wikiquote.org/wiki/Happiness",
                               quotes: [WikiquoteQuote(text: "True happiness is of a retired nature.", attribution: "Joseph Addison")],
                               missing: false)
wqc.put("happy", page: samplePage)
check(wqc.get("happy")?.page.title == "Happiness", "wikiquote memory cache")
Thread.sleep(forTimeInterval: 2.0)
let wqc2 = WikiquoteCache(directory: wqCacheDir, ttl: 60)
check(wqc2.get("happy")?.page.quotes.count == 1, "wikiquote disk cache")
let stale = WikiquoteCacheEntry(page: samplePage, date: Date().addingTimeInterval(-99999))
let fb = WikiquoteFallback.resolve(fresh: nil, stale: stale, networkError: "You appear to be offline.")
check(fb.page?.title == "Happiness", "offline fallback uses stale cache")
let fb2 = WikiquoteFallback.resolve(fresh: nil, stale: nil, networkError: "Wikiquote timed out.")
check(fb2.page == nil && fb2.message == "Wikiquote timed out.", "timeout with empty cache")
try? FileManager.default.removeItem(at: wqCacheDir)

print("== Wikiquote anti-noise")
if let data = try? Data(contentsOf: URL(fileURLWithPath: "\(wqDir)/wikiquote_redirect_happy.json")) {
    let redirects = WikiquoteParser.parseRedirects(data)
    check(redirects.contains(where: { $0.from == "Happy" && $0.to == "Happiness" }), "redirect Happy → Happiness")
    let page = WikiquoteParser.parsePage(data)
    check(page.title == "Happiness" && !page.missing, "redirected topic page title is Happiness")
    check(page.redirectedFrom == "Happy", "page records redirectedFrom Happy")
    check(page.quotes.contains(where: { $0.attribution.contains("Addison") }), "redirected topic page keeps attributed quotes")
    check(WikiquoteResolver.isCuratedTopicPage(page), "redirect target counts as curated topic page")
} else {
    check(false, "wikiquote_redirect_happy.json missing")
}

if let text = try? String(contentsOf: URL(fileURLWithPath: "\(wqDir)/wikiquote_noisy_sections.wikitext"), encoding: .utf8) {
    let quotes = WikiquoteParser.quotesFromWikitext(text)
    let blob = quotes.map { $0.text }.joined(separator: "\n")
    check(quotes.contains(where: { $0.text.contains("retired nature") }), "keeps sourced quote")
    check(quotes.contains(where: { $0.text.contains("meaning and the purpose") }), "keeps later clean section after excluded ones")
    check(!blob.lowercased().contains("misattributed line"), "strips Misattributed")
    check(!blob.lowercased().contains("nested misattributed"), "strips Misattributed subsection")
    check(!blob.lowercased().contains("disputed attribution"), "strips Disputed")
    check(!blob.lowercased().contains("unsourced viral"), "strips Unsourced")
    check(!blob.lowercased().contains("dialogue transcript"), "strips Dialogue")
    check(!blob.lowercased().contains("nested dialogue"), "strips Dialogue subsection")
    check(!blob.lowercased().contains("see also happiness"), "strips See also")
    check(!blob.lowercased().contains("external links should never"), "strips External links")
    check(WikiquoteParser.isExcludedHeading("MISATTRIBUTED"), "excluded heading match is case-insensitive")
} else {
    check(false, "wikiquote_noisy_sections.wikitext missing")
}

let syns = WikiquoteResolver.topSynonyms(["joyful", "merry", "gleeful"], excluding: "gleeful")
check(syns == ["joyful", "merry"], "top 1–2 synonyms exclude the searched word")
let candidates = WikiquoteResolver.topicCandidates(word: "gleeful", synonyms: ["joyful", "merry", "cheerful"])
check(candidates == ["gleeful", "joyful", "merry"], "topic candidates: word then 1–2 synonyms")
let joyPage = WikiquotePage(title: "Joy", url: "https://en.wikiquote.org/wiki/Joy",
                            quotes: [WikiquoteQuote(text: "Joy is the happiness of the soul.", attribution: "Someone")],
                            missing: false)
let annotated = WikiquoteResolver.annotate(joyPage, query: "gleeful", usedSynonym: "joyful")
check(annotated.topicLabel == "Joy", "synonym topic page gets topic label")
check(WikiquoteResolver.headerNote(page: annotated).contains("Topic: Joy"), "header shows Topic: Joy")
let flattery = WikiquoteResolver.annotate(
    WikiquotePage(title: "Flattery", url: "https://en.wikiquote.org/wiki/Flattery",
                  quotes: [WikiquoteQuote(text: "Flattery is the food of fools.", attribution: "Swift")],
                  missing: false),
    query: "sycophancy", usedSynonym: "flattery")
check(WikiquoteResolver.headerNote(page: flattery).contains("Topic: Flattery"), "header shows Topic: Flattery")
let same = WikiquoteResolver.annotate(joyPage, query: "Joy", usedSynonym: nil)
check(same.topicLabel == nil, "direct topic page has no synonym label")
let fromEvents = WikiquoteResolver.synonyms(from: [
    .word(text: "joyful", lookup: "joyful", more: false),
    .word(text: "merry", lookup: "merry", more: false),
    .word(text: "gleeful", lookup: "gleeful", more: false),
    .word(text: "OK", lookup: "ok", more: true)
], excluding: "gleeful")
check(fromEvents == ["joyful", "merry"], "synonyms from WordHippo events skip more-chips and the query")

if let searchData = try? Data(contentsOf: URL(fileURLWithPath: "\(wqDir)/wikiquote_search_dying_noisy.json")),
   let catData = try? Data(contentsOf: URL(fileURLWithPath: "\(wqDir)/wikiquote_categories_dying.json")) {
    var hits = WikiquoteParser.parseSearchHits(searchData)
    let cats = WikiquoteParser.parseCategories(catData)
    hits = hits.map { h in var x = h; x.categories = cats[h.title] ?? []; return x }
    check(WikiquoteResolver.isNoisyTitle("Happy Days (TV series)"), "TV series title suffix is noisy")
    check(WikiquoteResolver.isNoisyTitle("Spirited Away (film)"), "film title suffix is noisy")
    check(WikiquoteResolver.isNoisyCategories(["Category:1995 American films"]), "film categories are noisy")
    let ranked = WikiquoteResolver.rankSearchHits(hits, query: "dying")
    check(ranked.first?.title == "Death", "search fallback prefers Death over Die Hard films (got \(ranked.first?.title ?? "nil"))")
    check(!ranked.contains(where: { WikiquoteResolver.isNoisyTitle($0.title) }), "noisy TV/film/game titles filtered from fallback")
    check(WikiquoteResolver.bestSearchTitle(hits, query: "dying") == "Death", "best search title is Death")
} else {
    check(false, "noisy search/category fixtures missing")
}

print("== Wikiquote festive / fetch gate / tab state")
check(WikiquoteParser.pageURLRequest(title: "festive") != nil, "festive topic URL builds")
let festiveMissing = WikiquotePage(title: "Festive", url: "", quotes: [], missing: true)
check(!WikiquoteResolver.isCuratedTopicPage(festiveMissing), "festive has no curated Wikiquote topic page")
let festiveSyn = WikiquoteResolver.topSynonyms(["merry", "holiday", "celebratory"], excluding: "festive")
check(festiveSyn == ["merry", "holiday"], "festive synonym fallback uses top 1–2 WordHippo synonyms")

let gate = WikiquoteSynonymGate()
gate.beginWait()
check(gate.isWaiting, "festive fetch waits for synonyms after topic miss")
let won = gate.provide(["merry", "holiday"])
check(won == ["merry", "holiday"], "in-flight synonym arrival resumes the festive fetch")
check(gate.timeout() == nil, "timeout after synonym resume is a no-op")
check(!gate.isWaiting, "gate is idle after synonym resume")

let gate2 = WikiquoteSynonymGate()
gate2.beginWait()
check(gate2.provide([]) == nil, "empty synonym list does not resume early")
let timed = gate2.timeout()
check(timed != nil && timed!.isEmpty, "synonym wait timeout resumes with empty synonyms")
check(gate2.provide(["merry"]) == nil, "late synonyms after timeout do not double-resume")

check(WikiquoteTabPhase.afterClick(pageReady: false, error: nil) == .loading, "clicking Wikiquote during prefetch stays loading")
check(WikiquoteTabPhase.afterClick(pageReady: true, error: nil) == .ready, "clicking Wikiquote after prefetch success renders immediately")
check(WikiquoteTabPhase.afterClick(pageReady: false, error: "Wikiquote timed out.") == .error("Wikiquote timed out."), "clicking Wikiquote after prefetch error renders immediately")
check(WikiquoteTabPhase.afterFetch(success: true, quoteCount: 0, error: nil) == .empty("No Wikiquote quotes for this word."), "empty festive result clears loading")
check(WikiquoteTabPhase.afterFetch(success: false, quoteCount: 0, error: "You appear to be offline.") == .error("You appear to be offline."), "offline error clears loading")
check(WikiquoteTabPhase.afterFetch(success: false, quoteCount: 0, error: WikiquoteError.timeout.message) == .error("Wikiquote timed out."), "timeout error clears loading")
check(WikiquoteFetchLimits.totalTimeout >= 6 && WikiquoteFetchLimits.totalTimeout <= 8, "festive fetch has a 6–8 s hard timeout")
check(WikiquoteError.timeout.message == "Wikiquote timed out.", "timeout message is user-facing")

func honorificNameCore(_ raw: String) -> (core: String, role: String?)? {
    let stripped = NameHonorifics.stripLeading(in: raw)
    let name = stripped.name
    guard let first = name.first, first.isUppercase else { return nil }
    let tokens = name.split(separator: " ").map(String.init)
    let connectors: Set<String> = ["of", "the", "for", "and", "&", "de", "da", "del", "della", "di", "du", "van", "von", "der", "den",
                                   "la", "le", "al", "bin", "y", "on", "in", "at", "to", "st.", "e"]
    let significant = tokens.filter { !connectors.contains($0.lowercased()) }
    guard !significant.isEmpty else { return nil }
    for w in significant {
        guard let c = w.first(where: { $0.isLetter }), c.isUppercase else { return nil }
    }
    return (significant.joined(separator: " "), stripped.roleHint)
}

check(honorificNameCore("judge VanDyke")?.core == "VanDyke" && honorificNameCore("judge VanDyke")?.role == "judge", "lowercase judge VanDyke is a person core")
check(honorificNameCore("senator Rubio")?.core == "Rubio" && honorificNameCore("senator Rubio")?.role == "senator", "lowercase senator Rubio is a person core")
check(honorificNameCore("dr. Fauci")?.core == "Fauci" && honorificNameCore("dr. Fauci")?.role == "doctor", "lowercase dr. Fauci is a person core")
check(honorificNameCore("justice Thomas")?.core == "Thomas" && honorificNameCore("justice Thomas")?.role == "justice", "lowercase justice Thomas is a person core")
check(honorificNameCore("governor DeSantis")?.core == "DeSantis" && honorificNameCore("governor DeSantis")?.role == "governor", "lowercase governor DeSantis is a person core")
check(honorificNameCore("president Trump")?.core == "Trump" && honorificNameCore("president Trump")?.role == "president", "lowercase president Trump is a person core")
check(honorificNameCore("Judge VanDyke")?.core == "VanDyke", "capitalized Judge VanDyke still strips to VanDyke")
check(honorificNameCore("judge a book") == nil, "judge a book is not a name")
check(honorificNameCore("the judge said") == nil, "the judge said is not a name")
check(NameHonorifics.stripLeading(in: "judge").roleHint == nil, "a lone honorific is not stripped")

let vanDykePages: [[String: Any]] = [
    ["title": "Matthew VanDyke", "description": "American military advisor and filmmaker"],
    ["title": "Lawrence VanDyke", "description": "American judge (born 1972)"]
]
let plainVanDyke = WikiMatch.choose(query: "VanDyke", pages: vanDykePages)
check(plainVanDyke.best == nil, "VanDyke without a role hint does not auto-pick among two people")
let judged = WikiMatch.choose(query: "VanDyke", pages: vanDykePages, roleHint: "judge")
check(judged.best == "Lawrence VanDyke", "role hint judge prefers Lawrence VanDyke")
check(judged.alternatives.contains(where: { $0["wiki"] == "Matthew VanDyke" }), "Matthew VanDyke remains an alternative")
let judgedTitle = WikiMatch.choose(query: "VanDyke", pages: vanDykePages, roleHint: "Judge")
check(judgedTitle.best == "Lawrence VanDyke", "capitalized Judge hint still prefers Lawrence VanDyke")

print("== Etymology eligibility / Wiktionary parser")
check(EtymologyQuery.isEligible("salary"), "single dictionary word is eligible")
check(EtymologyQuery.isEligible("well-being"), "hyphenated word is eligible")
check(!EtymologyQuery.isEligible("up to snuff"), "multi-word phrase hides etymology")
check(!EtymologyQuery.isEligible("judge VanDyke"), "multi-word name hides etymology")
check(EtymologyTabPhase.afterClick(eligible: true, entryReady: false, finished: false) == .loading, "etymology click during prefetch stays loading")
check(EtymologyTabPhase.afterClick(eligible: true, entryReady: false, finished: true) == .empty("No etymology found"), "finished miss shows No etymology found")

func loadEtym(_ word: String) -> EtymologyEntry {
    let path = "\(dir)/wikt_\(word).wikitext"
    let text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
    return EtymologyParser.parseWikitext(text, word: word)
}
let salary = loadEtym("salary")
check(!salary.isEmpty && salary.senses.count == 1, "salary has one etymology")
check(salary.senses.first?.text.contains("Middle English") == true, "salary mentions Middle English")
check(salary.senses.first?.text.contains("salārium") == true || salary.senses.first?.text.contains("salarium") == true, "salary mentions Latin salarium")
check(salary.senses.first?.origin.contains("Latin") == true, "salary origin line includes Latin")
check(salary.senses.first?.text.contains("{{") == false, "salary prose has no wiki templates")
check(salary.wiktionaryURL.contains("wiktionary.org"), "salary links to Wiktionary")
check(salary.etymonlineURL.contains("etymonline.com/word/salary"), "salary links to Etymonline")

let nice = loadEtym("nice")
check(nice.senses.count >= 2, "nice has multiple etymologies")
check(nice.senses.contains(where: { $0.heading == "Etymology 1" }), "nice keeps Etymology 1")
check(nice.senses.first?.text.lowercased().contains("ignorant") == true || nice.senses.first?.text.contains("nescius") == true, "nice etymology 1 keeps the Latin root sense")
check(nice.senses.first?.text.contains("====") == false && nice.senses.first?.text.contains("Adjective") == false, "nice etymology stops before the adjective section")
check(salary.senses.first?.text.contains("cite-web") == false, "salary drops citation templates")

let quarantine = loadEtym("quarantine")
check(!quarantine.isEmpty, "quarantine has an etymology")
check(quarantine.senses.first?.text.contains("40") == true || quarantine.senses.first?.text.lowercased().contains("forty") == true || quarantine.senses.first?.origin.contains("Latin") == true, "quarantine keeps the forty-day origin")

let bank = loadEtym("bank")
check(bank.senses.count >= 2, "bank has multiple etymologies")
check(bank.senses.first?.text.contains("====") == false, "bank etymology stops before later sections")
check(bank.senses.contains(where: { $0.text.lowercased().contains("bench") || $0.origin.lowercased().contains("bench") || $0.text.lowercased().contains("banca") }), "bank etymology mentions the bench root")

let clue = loadEtym("clue")
check(!clue.isEmpty, "clue has an etymology")
check(clue.senses.first?.text.lowercased().contains("clew") == true, "clue traces to clew")

let missingEtym = EtymologyParser.parseAPI(Data(#"{"error":{"code":"missingtitle","info":"missing"}}"#.utf8), word: "xyzzyqqqnotaword")
check(missingEtym.isEmpty && missingEtym.missing, "missing Wiktionary page is an empty etymology")
check(EtymologyParser.parseWikitext("==English==\n===Noun===\n# A thing.\n", word: "thing").isEmpty, "entry without an Etymology section is empty")

let etymDir = FileManager.default.temporaryDirectory.appendingPathComponent("etym-test-\(UUID().uuidString)")
let etymCache = EtymologyCache(directory: etymDir, ttl: 60)
etymCache.put("salary", entry: salary)
check(etymCache.get("salary")?.entry.senses.count == 1, "etymology memory cache")
Thread.sleep(forTimeInterval: 2.0)
let etymCache2 = EtymologyCache(directory: etymDir, ttl: 60)
check(EtymologyFallback.resolve(fresh: nil, stale: etymCache2.get("salary", allowStale: true))?.word == "salary", "etymology disk cache")

print("== WordHippo challenge / fallback parsers")
let challengeHTML = (try? String(contentsOfFile: "\(dir)/wordhippo_challenge.html", encoding: .utf8)) ?? ""
check(WordHippoChallenge.isChallenge(status: 503, body: challengeHTML), "zenith 503 body is a Turnstile challenge")
check(challengeHTML.contains("cf-turnstile") && challengeHTML.contains("/what-is/recaptcha.bot"), "challenge page posts cf-turnstile-response")
check(!WordHippoChallenge.isChallenge(status: 200, body: "<html><div id=\"titleHeader\">zenith</div></html>"), "a normal results page is not a challenge")
check(LookupError.challenge.message.contains("browser check"), "challenge error is plain language")
check(!LookupError.challenge.message.contains("503"), "challenge error does not show raw HTTP 503")
check(WordHippoChallenge.isVerifyURL(URL(string: "https://www.wordhippo.com/what-is/recaptcha.bot")), "Turnstile form posts to recaptcha.bot")
check(!WordHippoChallenge.isCompletedCheck(url: URL(string: "https://www.wordhippo.com/what-is/another-word-for/zenith.html"), html: challengeHTML, sawVerifySubmit: false), "challenge page is not a completed check")
check(WordHippoChallenge.isCompletedCheck(url: URL(string: "https://www.wordhippo.com/what-is/another-word-for/zenith.html"), html: "<html><div id=\"titleHeader\">zenith</div></html>", sawVerifySubmit: true), "redirect after recaptcha.bot with a results page completes the check")
check(!WordHippoChallenge.isCompletedCheck(url: URL(string: "https://www.wordhippo.com/what-is/recaptcha.bot"), html: "ok", sawVerifySubmit: true), "the verify POST itself is not yet success")
check(ChallengePrompt.shouldAutoOpen(alreadyOpenedThisSession: false, windowVisible: false), "first gated lookup auto-opens the check")
check(!ChallengePrompt.shouldAutoOpen(alreadyOpenedThisSession: true, windowVisible: false), "later gated lookups do not auto-open again this session")
check(!ChallengePrompt.shouldAutoOpen(alreadyOpenedThisSession: false, windowVisible: true), "an already visible check window is not opened twice")

let happySyn = FallbackResults.parseDatamuse((try? Data(contentsOf: URL(fileURLWithPath: "\(dir)/datamuse_happy_syn.json"))) ?? Data(), excluding: "happy")
check(happySyn.contains("blessed") || happySyn.contains("blissful"), "Datamuse happy synonyms parse")
let zenithML = FallbackResults.parseDatamuse((try? Data(contentsOf: URL(fileURLWithPath: "\(dir)/datamuse_zenith_ml.json"))) ?? Data(), excluding: "zenith")
check(zenithML.contains("apex") && zenithML.contains("peak"), "Datamuse means-like fallback covers zenith")
let zenithSynStrict = FallbackResults.parseDatamuse(Data("[]".utf8), excluding: "zenith")
check(zenithSynStrict.isEmpty, "empty Datamuse synonym list stays empty")

let meaningData = (try? Data(contentsOf: URL(fileURLWithPath: "\(dir)/wikt_zenith_definition.json"))) ?? Data()
let meaning = FallbackResults.meaningEvents(fromDefinitionJSON: meaningData)
check(meaning.contains(where: { if case .definition(let h) = $0 { return h.lowercased().contains("highest") || h.lowercased().contains("sky") } else { return false } }), "Wiktionary definition fallback explains zenith")

let zenithWT = (try? String(contentsOfFile: "\(dir)/wikt_zenith.wikitext", encoding: .utf8)) ?? ""
let wikiSyn = FallbackResults.wikiList(zenithWT, template: "syn")
check(wikiSyn.contains("apex") && wikiSyn.contains("pinnacle"), "Wiktionary syn template lists zenith synonyms")
let zenithSents = FallbackResults.sentenceEvents(wikitext: zenithWT, word: "zenith")
check(zenithSents.contains(where: { if case .sentence(let s) = $0 { return s.lowercased().contains("zenith") } else { return false } }), "Wiktionary usage example becomes a sentence")
let synEvents = FallbackResults.wordEvents(wikiSyn, section: "Synonyms")
check(synEvents.contains(where: { if case .word(let t, _, _) = $0 { return t == "apex" } else { return false } }), "fallback synonym chips use the existing word events")

print("== Window collectionBehavior invariant")
check(WindowCollectionBehavior.conflicts(in: ["canJoinAllSpaces", "fullScreenAuxiliary"]).isEmpty, "canJoinAllSpaces with fullScreenAuxiliary is allowed")
check(WindowCollectionBehavior.conflicts(in: ["canJoinAllSpaces", "moveToActiveSpace"]) == ["canJoinAllSpaces + moveToActiveSpace"], "canJoinAllSpaces plus moveToActiveSpace is rejected")
check(WindowCollectionBehavior.conflicts(in: ["managed", "transient"]) == ["managed + transient"], "managed plus transient is rejected")
let sourceRoot = URL(fileURLWithPath: dir).deletingLastPathComponent().appendingPathComponent("Sources")
var behaviorAssignments = 0
if let enumerator = FileManager.default.enumerator(at: sourceRoot, includingPropertiesForKeys: nil) {
    for case let file as URL in enumerator where file.pathExtension == "swift" {
        let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.hasPrefix("//"), trimmed.contains("collectionBehavior =") else { continue }
            behaviorAssignments += 1
            let flags = WindowCollectionBehavior.flags(inAssignment: line)
            let bad = WindowCollectionBehavior.conflicts(in: flags)
            check(bad.isEmpty, "\(file.lastPathComponent) collectionBehavior has no exclusive flags (\(flags.joined(separator: ", ")))")
        }
    }
}
check(behaviorAssignments >= 2, "found the panel and check-window collectionBehavior assignments")

print("== WordHippo pluggable HTML fetcher")
final class StubWordHippoFetcher: WordHippoHTMLFetching {
    let fetchPath = "stub"
    var statusCode = 200
    var html = ""
    func fetch(url: URL, completion: @escaping (Result<WordHippoHTMLResponse, Error>) -> Void) {
        completion(.success(WordHippoHTMLResponse(statusCode: statusCode, html: html)))
    }
}
func waitForLookup(_ start: (@escaping (Result<[ResultEvent], Error>) -> Void) -> Void) -> Result<[ResultEvent], Error>? {
    var outcome: Result<[ResultEvent], Error>?
    start { outcome = $0 }
    let deadline = Date().addingTimeInterval(2)
    while outcome == nil && Date() < deadline {
        RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.02))
    }
    return outcome
}
let stub = StubWordHippoFetcher()
let happyHTML = (try? String(contentsOfFile: "\(dir)/wh_another-word-for_happy.html", encoding: .utf8)) ?? ""
stub.statusCode = 200
stub.html = happyHTML
let okClient = WordHippoClient(htmlFetcher: stub)
let okResult = waitForLookup { done in
    _ = okClient.lookup(word: "happy", tab: .synonyms, onEvents: { _ in }, onFinish: done)
}
var okWords = 0
if case .success(let events) = okResult {
    okWords = events.filter { if case .word = $0 { return true } else { return false } }.count
}
check(okWords > 10, "injected 200 HTML parses WordHippo synonyms (got \(okWords))")

stub.statusCode = 503
stub.html = challengeHTML
let gatedClient = WordHippoClient(htmlFetcher: stub)
let gated = waitForLookup { done in
    _ = gatedClient.lookup(word: "zenith", tab: .synonyms, onEvents: { _ in }, onFinish: done)
}
var sawChallenge = false
if case .failure(let err) = gated, let lookup = err as? LookupError, case .challenge = lookup { sawChallenge = true }
check(sawChallenge, "injected 503 Turnstile HTML becomes LookupError.challenge")

print(failures == 0 ? "ALL PASSED" : "\(failures) FAILURE(S)")
exit(failures == 0 ? 0 : 1)
