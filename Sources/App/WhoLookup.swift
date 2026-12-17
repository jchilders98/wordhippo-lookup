import Foundation

/// One "Who is this?" lookup. Fires every source in parallel and streams each section to the panel as
/// soon as it is ready (onSection, main queue). Only sourced facts are shown; nothing is inferred.
///
/// Sources (all free, no AI):  Wikipedia REST (search + summary) · Wikidata (claims + labels) ·
/// FEC OpenFEC schedule_a (individual contributions) · Google News RSS + Bing News RSS + GDELT DOC 2.0 ·
/// ProPublica Nonprofit Explorer.  Identifier links: InfluenceWatch, AllSides, OpenSecrets, Ballotpedia.
final class WhoLookup {
    typealias Section = [String: Any]
    private let http = WhoHTTP.shared
    private let query: String
    private var kind: NameKind
    private let forcedWiki: String?
    private var cancelled = false
    private let onSection: (Section) -> Void
    private let onLayout: ([[String: String]]) -> Void
    private let onKind: (NameKind) -> Void

    // State shared between sources
    private var wikiTitle: String?
    private var wikiURL: String?
    private var qid: String?
    private var ein: String?
    private var extIDs: [String: String] = [:]
    private var fecStarted = false
    private var orgStarted = false
    private var news = NewsAccumulator()
    private var newsPending = 0
    private var ownHost: String?

    static let day: TimeInterval = 86400

    init(name: String, kind: NameKind, wikiTitle: String?,
         onLayout: @escaping ([[String: String]]) -> Void,
         onSection: @escaping (Section) -> Void,
         onKind: @escaping (NameKind) -> Void) {
        self.query = name
        self.kind = kind
        self.forcedWiki = wikiTitle
        self.onLayout = onLayout
        self.onSection = onSection
        self.onKind = onKind
    }

    func cancel() { cancelled = true }

    static func layout(for kind: NameKind) -> [[String: String]] {
        var l: [[String: String]] = [["id": "bio", "title": "Who"], ["id": "facts", "title": "Affiliations (Wikidata)"]]
        switch kind {
        case .person: l.append(["id": "money", "title": "Political money (FEC)"])
        case .organization:
            l.append(["id": "org", "title": "Nonprofit filings (ProPublica)"])
            l.append(["id": "money", "title": "Employee political giving (FEC)"])
        case .unknown: break
        }
        l.append(["id": "news", "title": "Media appearances"])
        l.append(["id": "links", "title": "More sources"])
        return l
    }

    func start() {
        onLayout(WhoLookup.layout(for: kind))
        startNews()
        resolveWikipedia()
        if kind == .person { startFEC() }
    }

    private func emit(_ s: Section) {
        guard !cancelled else { return }
        onSection(s)
    }

    private func setKind(_ k: NameKind) {
        guard k != kind, k != .unknown else { return }
        kind = k
        onKind(k)
        onLayout(WhoLookup.layout(for: k))
        if k == .person { startFEC() }
        if k == .organization, wikiTitle != nil || qid != nil { startOrg(); startFEC() }
    }

    // MARK: Wikipedia

    private func resolveWikipedia() {
        if let t = forcedWiki { fetchSummary(title: t, alternatives: []); return }
        guard let url = WhoURL.make("https://en.wikipedia.org/w/rest.php/v1/search/title", [("q", query), ("limit", "8")]) else { return }
        http.getJSON(url, ttl: 7 * WhoLookup.day) { [weak self] r in
            guard let self = self, !self.cancelled else { return }
            guard case .success(let j) = r, let pages = (j as? [String: Any])?["pages"] as? [[String: Any]] else {
                self.bioMissing(reason: "Wikipedia didn’t answer.", choices: []); return
            }
            let pick = WikiMatch.choose(query: self.query, pages: pages)
            if let best = pick.best {
                self.fetchSummary(title: best, alternatives: pick.alternatives)
            } else {
                self.bioMissing(reason: "No Wikipedia article matches “\(self.query)”.", choices: pick.alternatives)
            }
        }
    }

    private func fetchSummary(title: String, alternatives: [[String: String]]) {
        guard let url = URL(string: "https://en.wikipedia.org/api/rest_v1/page/summary/" + WhoURL.path(title)) else { return }
        http.getJSON(url, ttl: 7 * WhoLookup.day) { [weak self] r in
            guard let self = self, !self.cancelled else { return }
            guard case .success(let j) = r, let d = j as? [String: Any] else {
                self.bioMissing(reason: "Couldn’t load the Wikipedia summary.", choices: alternatives); return
            }
            let type = d["type"] as? String ?? ""
            if type == "disambiguation" {
                self.disambiguate(title: title, fallback: alternatives)
                return
            }
            let pageURL = ((d["content_urls"] as? [String: Any])?["desktop"] as? [String: Any])?["page"] as? String
                ?? "https://en.wikipedia.org/wiki/" + WhoURL.path(title)
            self.wikiTitle = d["title"] as? String ?? title
            self.wikiURL = pageURL
            var card: [String: Any] = ["k": "card", "title": d["title"] as? String ?? title, "u": pageURL]
            if let desc = d["description"] as? String { card["desc"] = desc }
            if let ex = d["extract"] as? String { card["text"] = WhoLookup.trimExtract(ex) }
            if let th = (d["thumbnail"] as? [String: Any])?["source"] as? String { card["img"] = th }
            var rows: [[String: Any]] = [card]
            let alts = alternatives.filter { $0["wiki"] != title && $0["wiki"] != (d["title"] as? String) }
            if !alts.isEmpty {
                rows.append(["k": "sub", "t": "Not the right one?"])
                for a in alts.prefix(3) { rows.append(["k": "choice", "sm": true, "t": a["t"] ?? "", "sub": a["sub"] ?? "", "wiki": a["wiki"] ?? ""]) }
            }
            self.emit(["id": "bio", "title": "Who", "state": "ok", "rows": rows,
                       "src": [["t": "Wikipedia", "u": pageURL]]])
            if let q = d["wikibase_item"] as? String {
                self.qid = q
                self.fetchWikidata(q)
            } else {
                self.emit(["id": "facts", "title": "Affiliations (Wikidata)", "state": "empty", "note": "No Wikidata item linked."])
                self.afterIdentity()
            }
        }
    }

    private func disambiguate(title: String, fallback: [[String: String]]) {
        // Pull the article titles that carry the name (e.g. "John Smith (economist)").
        guard let url = WhoURL.make("https://en.wikipedia.org/w/api.php",
                                    [("action", "query"), ("list", "search"), ("srsearch", "intitle:\"\(query)\""),
                                     ("srlimit", "10"), ("format", "json"), ("srprop", "snippet")]) else { return }
        http.getJSON(url, ttl: 7 * WhoLookup.day) { [weak self] r in
            guard let self = self, !self.cancelled else { return }
            var choices: [[String: String]] = []
            if case .success(let j) = r,
               let list = ((j as? [String: Any])?["query"] as? [String: Any])?["search"] as? [[String: Any]] {
                for p in list {
                    guard let t = p["title"] as? String, t != title, !t.lowercased().contains("disambiguation") else { continue }
                    let snip = WhoLookup.stripTags(p["snippet"] as? String ?? "")
                    choices.append(["t": t, "sub": String(snip.prefix(110)), "wiki": t])
                }
            }
            if choices.isEmpty { choices = fallback }
            let page = "https://en.wikipedia.org/wiki/" + WhoURL.path(title)
            var rows: [[String: Any]] = [["k": "text", "t": "“\(self.query)” is ambiguous on Wikipedia. Pick one:"]]
            for c in choices.prefix(8) { rows.append(["k": "choice", "t": c["t"] ?? "", "sub": c["sub"] ?? "", "wiki": c["wiki"] ?? ""]) }
            self.emit(["id": "bio", "title": "Who", "state": "ok", "rows": rows,
                       "src": [["t": "Wikipedia disambiguation", "u": page]]])
            self.emit(["id": "facts", "title": "Affiliations (Wikidata)", "state": "empty", "note": "Pick a match above to see affiliations."])
            self.afterIdentity()
        }
    }

    private func bioMissing(reason: String, choices: [[String: String]]) {
        var rows: [[String: Any]] = [["k": "text", "t": reason + (kind == .person ? " Showing FEC and news results for the name only." : "")]]
        if !choices.isEmpty {
            rows.append(["k": "sub", "t": "Did you mean"])
            for c in choices.prefix(4) { rows.append(["k": "choice", "t": c["t"] ?? "", "sub": c["sub"] ?? "", "wiki": c["wiki"] ?? ""]) }
        }
        let search = WhoURL.make("https://en.wikipedia.org/w/index.php", [("search", query)])?.absoluteString ?? ""
        emit(["id": "bio", "title": "Who", "state": "ok", "rows": rows, "src": [["t": "Wikipedia search", "u": search]]])
        emit(["id": "facts", "title": "Affiliations (Wikidata)", "state": "empty", "note": "No Wikipedia/Wikidata entry, so no structured affiliations."])
        afterIdentity()
    }

    // MARK: Wikidata

    /// (property, label, kinds it applies to). Order = display order.
    private static let props: [(String, String)] = [
        ("P31", "Type"), ("P102", "Political party"), ("P1142", "Political ideology"), ("P1387", "Political alignment"),
        ("P106", "Occupation"), ("P39", "Positions held"), ("P108", "Employer"), ("P463", "Member of"),
        ("P1416", "Affiliation"), ("P69", "Educated at"), ("P101", "Field of work"),
        ("P112", "Founded by"), ("P571", "Founded"), ("P159", "Headquarters"), ("P488", "Chair"), ("P169", "CEO"),
        ("P1037", "Director / manager"), ("P749", "Parent organization"), ("P127", "Owned by"),
        ("P452", "Industry"), ("P2139", "Revenue"), ("P569", "Born"), ("P856", "Website")
    ]
    private static let idProps = ["P1297", "P11615", "P10006", "P2686", "P4691", "P2390"]

    private func fetchWikidata(_ q: String) {
        guard let url = WhoURL.make("https://www.wikidata.org/w/api.php",
                                    [("action", "wbgetentities"), ("ids", q), ("props", "claims"), ("format", "json")]) else { return }
        http.getJSON(url, ttl: 7 * WhoLookup.day) { [weak self] r in
            guard let self = self, !self.cancelled else { return }
            guard case .success(let j) = r,
                  let ent = ((j as? [String: Any])?["entities"] as? [String: Any])?[q] as? [String: Any],
                  let claims = ent["claims"] as? [String: Any] else {
                self.emit(["id": "facts", "title": "Affiliations (Wikidata)", "state": "error", "note": "Wikidata didn’t answer."])
                self.afterIdentity(); return
            }
            let parsed = WikidataFacts.parse(claims: claims, props: WhoLookup.props.map { $0.0 }, idProps: WhoLookup.idProps)
            self.extIDs = parsed.ids
            if let site = parsed.strings["P856"]?.first?.url, let h = URL(string: site)?.host {
                self.ownHost = h.replacingOccurrences(of: "www.", with: "")
            }
            if self.newsPending < 3 { self.renderNews() }
            if let e = parsed.ids["P1297"] { self.ein = e.replacingOccurrences(of: "-", with: "") }
            let isHuman = parsed.items["P31"]?.contains(where: { $0.id == "Q5" }) ?? false
            if isHuman { self.setKind(.person) } else if !(parsed.items["P31"] ?? []).isEmpty { self.setKind(.organization) }
            let ids = Array(Set(parsed.items.values.flatMap { $0.map { $0.id } })).sorted()
            self.fetchLabels(ids) { labels in
                guard !self.cancelled else { return }
                var rows: [[String: Any]] = []
                for (p, label) in WhoLookup.props {
                    if p == "P31" && isHuman { continue }
                    var items: [[String: Any]] = []
                    for v in parsed.items[p] ?? [] {
                        guard let name = labels[v.id] else { continue }
                        var it: [String: Any] = ["t": name + (v.years.isEmpty ? "" : " (\(v.years))"),
                                                 "u": "https://www.wikidata.org/wiki/\(v.id)", "who": name]
                        if v.id == "Q5" { it.removeValue(forKey: "who") }
                        items.append(it)
                    }
                    for s in parsed.strings[p] ?? [] {
                        var it: [String: Any] = ["t": s.text]
                        if let u = s.url { it["u"] = u }
                        items.append(it)
                    }
                    if !items.isEmpty {
                        var row: [String: Any] = ["k": "kv", "label": label, "items": Array(items.prefix(p == "P39" ? 8 : 6))]
                        if p == "P1142" || p == "P1387" { row["hl"] = true }
                        if items.count > 8 { row["more"] = items.count - 8 }
                        rows.append(row)
                    }
                }
                let src: [[String: String]] = [["t": "Wikidata \(q)", "u": "https://www.wikidata.org/wiki/\(q)"]]
                if rows.isEmpty {
                    self.emit(["id": "facts", "title": "Affiliations (Wikidata)", "state": "empty", "note": "Wikidata lists no party, employer or membership data.", "src": src])
                } else {
                    if !rows.contains(where: { ($0["label"] as? String) == "Political ideology" || ($0["label"] as? String) == "Political alignment" }) {
                        rows.append(["k": "text", "t": "Wikidata states no political ideology for this entry. None is inferred here."])
                    }
                    self.emit(["id": "facts", "title": "Affiliations (Wikidata)", "state": "ok", "rows": rows, "src": src])
                }
                self.afterIdentity()
            }
        }
    }

    private func fetchLabels(_ ids: [String], completion: @escaping ([String: String]) -> Void) {
        guard !ids.isEmpty else { completion([:]); return }
        var out: [String: String] = [:]
        let chunks = stride(from: 0, to: ids.count, by: 50).map { Array(ids[$0..<min($0 + 50, ids.count)]) }
        var left = chunks.count
        for c in chunks {
            guard let url = WhoURL.make("https://www.wikidata.org/w/api.php",
                                        [("action", "wbgetentities"), ("ids", c.joined(separator: "|")), ("props", "labels"),
                                         ("languages", "en"), ("languagefallback", "1"), ("format", "json")]) else { left -= 1; continue }
            http.getJSON(url, ttl: 30 * WhoLookup.day) { r in
                if case .success(let j) = r, let ents = (j as? [String: Any])?["entities"] as? [String: Any] {
                    for (k, v) in ents {
                        if let l = ((v as? [String: Any])?["labels"] as? [String: Any])?["en"] as? [String: Any],
                           let s = l["value"] as? String { out[k] = s }
                    }
                }
                left -= 1
                if left == 0 { completion(out) }
            }
        }
        if left == 0 { completion(out) }
    }

    /// Runs once identity is settled (or known to be missing): kind-dependent sources + link list.
    private var identityDone = false
    private func afterIdentity() {
        guard !identityDone else { return }
        identityDone = true
        if kind == .organization { startOrg(); startFEC() }
        if kind == .person { startFEC() }
        if kind == .unknown {
            // Untyped and no Wikidata: decide by shape. Two to four words → try FEC as a person.
            let n = NameDetector.personCore(query).count
            if (2...4).contains(n) { setKind(.person) }
        }
        emitLinks()
    }

    // MARK: Links (identifier-based where Wikidata has them, otherwise labelled as a search)

    private func emitLinks() {
        var rows: [[String: Any]] = []
        func add(_ t: String, _ u: String?, _ sub: String) { if let u = u { rows.append(["k": "link", "t": t, "u": u, "sub": sub]) } }
        let q = query
        if let id = extIDs["P11615"] { add("InfluenceWatch profile", "https://www.influencewatch.org/" + id, "influencewatch.org") }
        else { add("Search InfluenceWatch", WhoURL.make("https://www.influencewatch.org/", [("s", q)])?.absoluteString, "no profile linked in Wikidata") }
        if let id = extIDs["P10006"] { add("AllSides media-bias page", "https://www.allsides.com/news-source/" + id, "allsides.com") }
        else { add("Search AllSides", WhoURL.make("https://www.allsides.com/search", [("search", q)])?.absoluteString, "no rating linked in Wikidata") }
        if let id = extIDs["P2686"] { add("OpenSecrets profile", "https://www.opensecrets.org/personal-finances/net-worth?cid=" + id, "opensecrets.org") }
        else if let id = extIDs["P4691"] { add("OpenSecrets organization profile", "https://www.opensecrets.org/orgs/summary.php?id=" + id, "opensecrets.org") }
        else { add("Search OpenSecrets", WhoURL.make("https://www.opensecrets.org/search", [("q", q)])?.absoluteString, "opensecrets.org") }
        if let id = extIDs["P2390"] { add("Ballotpedia", "https://ballotpedia.org/" + WhoURL.path(id), "ballotpedia.org") }
        if let w = wikiURL { add("Wikipedia article", w, "en.wikipedia.org") }
        if let q = qid { add("Wikidata item", "https://www.wikidata.org/wiki/\(q)", "wikidata.org") }
        if kind != .organization {
            add("FEC contributions search", WhoURL.make("https://www.fec.gov/data/receipts/individual-contributions/", [("contributor_name", q)])?.absoluteString, "fec.gov")
        }
        emit(["id": "links", "title": "More sources", "state": "ok", "rows": rows])
    }

    // MARK: FEC

    private func startFEC() {
        guard !fecStarted else { return }
        let core = NameDetector.personCore(query)
        if kind == .organization {
            fecStarted = true
            fetchFEC(params: [("contributor_employer", query)], person: nil)
            return
        }
        guard kind == .person else { return }
        fecStarted = true
        guard core.count >= 2 else {
            emit(["id": "money", "title": "Political money (FEC)", "state": "empty",
                  "note": "Need a first and last name to search FEC contributions."]); return
        }
        fetchFEC(params: [("contributor_name", core.joined(separator: " "))], person: (core.first!, core.last!))
    }

    private func fetchFEC(params: [(String, String)], person: (String, String)?) {
        let key = Settings.fecAPIKey
        let title = person == nil ? "Employee political giving (FEC)" : "Political money (FEC)"
        // Recent cycles only (2016+): FEC's name search is much faster with cycles given, and older
        // giving matters less. Their search can still take 15–30 s for some names.
        let cycles = stride(from: 2026, through: 2016, by: -2).map { ("two_year_transaction_period", "\($0)") }
        let items = params + [("is_individual", "true"), ("per_page", "100"), ("sort", "-contribution_receipt_date"),
                              ("sort_hide_null", "false")] + cycles + [("api_key", key)]
        guard let url = WhoURL.make("https://api.open.fec.gov/v1/schedules/schedule_a/", items) else { return }
        let page = WhoURL.make("https://www.fec.gov/data/receipts/individual-contributions/",
                               params.map { ($0.0, $0.1) })?.absoluteString ?? "https://www.fec.gov/data/"
        emit(["id": "money", "title": title, "state": "loading", "note": "Searching FEC itemized contributions since 2015… (FEC can take up to 30 s)"])
        http.getJSON(url, ttl: 3 * WhoLookup.day, timeout: 35) { [weak self] r in
            guard let self = self, !self.cancelled else { return }
            let demo = key == "DEMO_KEY"
            let keyNote = demo ? "Using FEC’s shared DEMO_KEY (a few lookups per hour). A free personal key from api.data.gov/signup raises that to 1,000/hour — menu bar ▸ FEC API Key…" : nil
            switch r {
            case .failure(let e):
                var note = "FEC: \(e.message)."
                if case .rateLimited = e { note = "FEC rate limit reached." }
                if case .http(let c) = e, c == 403 { note = "FEC rejected the API key." }
                self.emit(["id": "money", "title": title, "state": "error", "note": note + (keyNote.map { " " + $0 } ?? ""),
                           "src": [["t": "FEC search", "u": page]]])
            case .success(let j):
                let results = ((j as? [String: Any])?["results"] as? [[String: Any]]) ?? []
                let total = (((j as? [String: Any])?["pagination"] as? [String: Any])?["count"] as? Int) ?? results.count
                let rows = FECSummary.rows(results: results, person: person, totalCount: total)
                var s: Section = ["id": "money", "title": title, "state": rows.isEmpty ? "empty" : "ok", "rows": rows,
                                  "src": [["t": "FEC individual contributions", "u": page]]]
                if rows.isEmpty {
                    s["note"] = person == nil ? "No itemized contributions list “\(self.query)” as employer."
                                              : "No itemized federal contributions (over $200 a cycle) found under this name since 2015."
                }
                if let k = keyNote, demo { s["foot"] = k }
                self.emit(s)
            }
        }
    }

    // MARK: ProPublica Nonprofit Explorer

    private func startOrg() {
        guard !orgStarted else { return }
        orgStarted = true
        let title = "Nonprofit filings (ProPublica)"
        if let e = ein { fetchOrg(ein: e, title: title, others: []); return }
        guard let url = WhoURL.make("https://projects.propublica.org/nonprofits/api/v2/search.json", [("q", query)]) else { return }
        http.getJSON(url, ttl: 7 * WhoLookup.day) { [weak self] r in
            guard let self = self, !self.cancelled else { return }
            guard case .success(let j) = r, let orgs = (j as? [String: Any])?["organizations"] as? [[String: Any]] else {
                self.emit(["id": "org", "title": title, "state": "error", "note": "ProPublica didn’t answer."]); return
            }
            let want = WikiMatch.norm(self.query)
            let exact = orgs.filter { WikiMatch.norm($0["name"] as? String ?? "") == want }
            if exact.count == 1, let e = exact[0]["ein"] {
                self.fetchOrg(ein: "\(e)", title: title, others: [])
            } else if exact.isEmpty && orgs.isEmpty {
                self.emit(["id": "org", "title": title, "state": "empty", "note": "No US nonprofit filings found under this name."])
            } else {
                let list = (exact.isEmpty ? orgs : exact).prefix(6)
                var rows: [[String: Any]] = [["k": "text", "t": "Several nonprofits use this name (no EIN in Wikidata to pick one):"]]
                for o in list {
                    let e = "\(o["ein"] ?? "")"
                    rows.append(["k": "link", "t": o["name"] as? String ?? "?",
                                 "u": "https://projects.propublica.org/nonprofits/organizations/\(e)",
                                 "sub": [o["city"] as? String, o["state"] as? String].compactMap { $0 }.joined(separator: ", ") + " · EIN \(WhoLookup.fmtEIN(e))"])
                }
                self.emit(["id": "org", "title": title, "state": "ok", "rows": rows,
                           "src": [["t": "ProPublica search", "u": WhoURL.make("https://projects.propublica.org/nonprofits/search", [("q", self.query)])?.absoluteString ?? ""]]])
            }
        }
    }

    private func fetchOrg(ein: String, title: String, others: [[String: Any]]) {
        guard let url = URL(string: "https://projects.propublica.org/nonprofits/api/v2/organizations/\(ein).json") else { return }
        let page = "https://projects.propublica.org/nonprofits/organizations/\(ein)"
        http.getJSON(url, ttl: 7 * WhoLookup.day) { [weak self] r in
            guard let self = self, !self.cancelled else { return }
            guard case .success(let j) = r, let d = j as? [String: Any], let o = d["organization"] as? [String: Any] else {
                self.emit(["id": "org", "title": title, "state": "empty", "note": "No ProPublica record for EIN \(WhoLookup.fmtEIN(ein)).",
                           "src": [["t": "ProPublica", "u": page]]]); return
            }
            var rows: [[String: Any]] = []
            let loc = [o["city"] as? String, o["state"] as? String].compactMap { $0 }.joined(separator: ", ")
            rows.append(["k": "kv", "label": "Organization", "items": [["t": (o["name"] as? String ?? "?") + (loc.isEmpty ? "" : " — " + loc), "u": page]]])
            var ids: [[String: Any]] = [["t": "EIN " + WhoLookup.fmtEIN(ein), "u": page]]
            if let sc = o["subsection_code"] as? Int { ids.append(["t": "501(c)(\(sc))"]) }
            if let nt = o["ntee_code"] as? String { ids.append(["t": "NTEE \(nt)"]) }
            rows.append(["k": "kv", "label": "Tax status", "items": ids])
            let filings = (d["filings_with_data"] as? [[String: Any]]) ?? []
            if filings.isEmpty {
                rows.append(["k": "text", "t": "No itemized 990 data; see the ProPublica page for PDFs."])
            }
            for f in filings.prefix(3) {
                let yr = "\(f["tax_prd_yr"] ?? "?")"
                let rev = WhoLookup.money(f["totrevenue"])
                let exp = WhoLookup.money(f["totfuncexpns"])
                let assets = WhoLookup.money(f["totassetsend"])
                var link: [String: Any] = ["k": "link", "t": "\(yr): revenue \(rev) · expenses \(exp)", "sub": "assets \(assets) · Form 990"]
                link["u"] = (f["pdf_url"] as? String) ?? page
                rows.append(link)
            }
            self.emit(["id": "org", "title": title, "state": "ok", "rows": rows, "src": [["t": "ProPublica Nonprofit Explorer", "u": page]]])
        }
    }

    // MARK: News (Google News RSS + Bing News RSS + GDELT, merged as they arrive)

    private func startNews() {
        let q = "\"\(query)\""
        newsPending = 3
        emit(["id": "news", "title": "Media appearances", "state": "loading", "note": "Searching news…"])
        if let u = WhoURL.make("https://news.google.com/rss/search", [("q", q + " when:90d"), ("hl", "en-US"), ("gl", "US"), ("ceid", "US:en")]) {
            http.get(u, ttl: 3 * 3600, validate: { $0.count > 200 }) { [weak self] r in
                guard let self = self, !self.cancelled else { return }
                if case .success(let d) = r { self.news.add(RSSNews.parse(d, source: .google)) } else { self.news.failed.append("Google News") }
                self.news.sourcesOK += (try? r.get()) != nil ? ["Google News"] : []
                self.newsArrived()
            }
        }
        if let u = WhoURL.make("https://www.bing.com/news/search", [("q", q), ("format", "rss"), ("count", "30")]) {
            http.get(u, ttl: 3 * 3600, validate: { $0.count > 200 }) { [weak self] r in
                guard let self = self, !self.cancelled else { return }
                if case .success(let d) = r { self.news.add(RSSNews.parse(d, source: .bing)) } else { self.news.failed.append("Bing News") }
                self.news.sourcesOK += (try? r.get()) != nil ? ["Bing News"] : []
                self.newsArrived()
            }
        }
        if let u = WhoURL.make("https://api.gdeltproject.org/api/v2/doc/doc",
                               [("query", q + " sourcelang:english"), ("mode", "artlist"), ("maxrecords", "75"),
                                ("format", "json"), ("timespan", "3months"), ("sort", "datedesc")]) {
            // GDELT is often overloaded / rate-limited: short timeout, never blocks the other sources.
            http.get(u, ttl: 6 * 3600, timeout: 9, validate: { d in
                (try? JSONSerialization.jsonObject(with: d)) != nil
            }) { [weak self] r in
                guard let self = self, !self.cancelled else { return }
                if case .success(let d) = r { self.news.add(GDELTNews.parse(d)); self.news.sourcesOK.append("GDELT") }
                else { self.news.failed.append("GDELT") }
                self.newsArrived()
            }
        }
    }

    private func newsArrived() {
        newsPending -= 1
        renderNews()
    }

    /// Re-rendered whenever a source answers or identity (own website / title) becomes known.
    private func renderNews() {
        let done = newsPending <= 0
        var own: Set<String> = [WikiMatch.norm(query)]
        if let t = wikiTitle { own.insert(WikiMatch.norm(t)) }
        let (rows, excluded) = news.rows(excludingOutlets: own, host: ownHost)
        var src: [[String: String]] = []
        if let g = WhoURL.make("https://news.google.com/search", [("q", "\"\(query)\""), ("hl", "en-US"), ("gl", "US"), ("ceid", "US:en")]) {
            src.append(["t": "Google News", "u": g.absoluteString])
        }
        if let b = WhoURL.make("https://www.bing.com/news/search", [("q", "\"\(query)\"")]) { src.append(["t": "Bing News", "u": b.absoluteString]) }
        if let g = WhoURL.make("https://api.gdeltproject.org/api/v2/doc/doc", [("query", "\"\(query)\""), ("mode", "artlist"), ("timespan", "3months")]) {
            src.append(["t": "GDELT", "u": g.absoluteString])
        }
        var s: Section = ["id": "news", "title": "Media appearances", "rows": rows, "src": src]
        if rows.isEmpty {
            s["state"] = done ? "empty" : "loading"
            s["note"] = done ? "No news mentions found in the last ~3 months." : "Searching news…"
        } else {
            s["state"] = "ok"
        }
        var foot = "Exact-phrase search, last ~90 days. Sources answered: " + (news.sourcesOK.isEmpty ? "none yet" : news.sourcesOK.joined(separator: ", ")) + "."
        if done, !news.failed.isEmpty { foot += " Unavailable: " + news.failed.joined(separator: ", ") + "." }
        if excluded > 0 { foot += " \(excluded) items published by \(wikiTitle ?? query) itself are left out." }
        if !done { foot += " Still waiting on \(newsPending)." }
        s["foot"] = foot
        emit(s)
    }

    // MARK: Formatting helpers

    static func trimExtract(_ s: String) -> String {
        if s.count <= 600 { return s }
        let cut = s.prefix(600)
        if let dot = cut.lastIndex(of: ".") { return String(cut[...dot]) }
        return String(cut) + "…"
    }
    static func stripTags(_ s: String) -> String { return WordUtil.plainText(fromHTML: s) }
    static func fmtEIN(_ e: String) -> String {
        let d = e.filter { $0.isNumber }
        guard d.count == 9 else { return e }
        return String(d.prefix(2)) + "-" + String(d.dropFirst(2))
    }
    static func money(_ v: Any?) -> String {
        let n: Double
        if let i = v as? Int { n = Double(i) } else if let d = v as? Double { n = d } else if let s = v as? String, let d = Double(s) { n = d } else { return "—" }
        let a = abs(n)
        if a >= 1e9 { return String(format: "$%.1fB", n / 1e9) }
        if a >= 1e6 { return String(format: "$%.1fM", n / 1e6) }
        if a >= 1e4 { return String(format: "$%.0fK", n / 1e3) }
        let f = NumberFormatter(); f.numberStyle = .currency; f.maximumFractionDigits = 0; f.currencyCode = "USD"
        return f.string(from: NSNumber(value: n)) ?? "$\(Int(n))"
    }
}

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

    /// best = title to show; alternatives = other plausible pages (for "Not the right one?").
    static func choose(query: String, pages: [[String: Any]]) -> (best: String?, alternatives: [[String: String]]) {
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
        if best == nil, let first = alts.first, qTokens.count >= 2 || alts.count == 1 {
            best = first["wiki"]; alts.removeFirst()
        }
        if best == nil { return (nil, Array((alts + others).prefix(4))) }
        return (best, Array(alts.prefix(4)))
    }
}

// MARK: - Wikidata claim parsing

enum WikidataFacts {
    struct ItemValue { var id: String; var years: String }
    struct StringValue { var text: String; var url: String? }

    static func parse(claims: [String: Any], props: [String], idProps: [String])
        -> (items: [String: [ItemValue]], strings: [String: [StringValue]], ids: [String: String]) {
        var items: [String: [ItemValue]] = [:]
        var strings: [String: [StringValue]] = [:]
        var ids: [String: String] = [:]
        for p in props {
            guard let list = claims[p] as? [[String: Any]] else { continue }
            // Preferred-rank first, deprecated dropped; newest first for time-bounded claims.
            let usable = list.filter { ($0["rank"] as? String) != "deprecated" }
            var seen = Set<String>()
            var vals: [(ItemValue, Int)] = []
            for c in usable {
                guard let snak = c["mainsnak"] as? [String: Any], let dv = snak["datavalue"] as? [String: Any] else { continue }
                let v = dv["value"]
                if let o = v as? [String: Any], let id = o["id"] as? String {
                    guard !seen.contains(id) else { continue }
                    seen.insert(id)
                    let q = c["qualifiers"] as? [String: Any] ?? [:]
                    let start = year(q["P580"]), end = year(q["P582"])
                    var yrs = ""
                    if let s = start { yrs = end.map { "\(s)–\($0)" } ?? "\(s)–" } else if let e = end { yrs = "–\(e)" }
                    vals.append((ItemValue(id: id, years: yrs), start ?? 0))
                } else if let o = v as? [String: Any], let t = o["time"] as? String {
                    strings[p, default: []].append(StringValue(text: formatTime(t, precision: o["precision"] as? Int ?? 9), url: nil))
                } else if let o = v as? [String: Any], let amt = o["amount"] as? String, p == "P2139" {
                    if strings[p] == nil { strings[p] = [StringValue(text: WhoLookup.money(amt.replacingOccurrences(of: "+", with: "")) + " (a Wikidata figure; see 990s below)", url: nil)] }
                } else if let s = v as? String, p == "P856" {
                    strings[p, default: []].append(StringValue(text: s.replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: ""), url: s))
                }
            }
            if !vals.isEmpty {
                let sorted = vals.enumerated().sorted { a, b in
                    if a.element.1 != b.element.1 { return a.element.1 > b.element.1 }
                    return a.offset < b.offset
                }.map { $0.element.0 }
                items[p] = sorted
            }
        }
        for p in idProps {
            if let list = claims[p] as? [[String: Any]],
               let s = ((list.first?["mainsnak"] as? [String: Any])?["datavalue"] as? [String: Any])?["value"] as? String {
                ids[p] = s
            }
        }
        return (items, strings, ids)
    }

    private static func year(_ q: Any?) -> Int? {
        guard let arr = q as? [[String: Any]],
              let t = ((arr.first?["datavalue"] as? [String: Any])?["value"] as? [String: Any])?["time"] as? String else { return nil }
        let digits = t.dropFirst().prefix(4)
        return Int(digits)
    }

    private static func formatTime(_ t: String, precision: Int) -> String {
        // "+1973-02-16T00:00:00Z"
        let body = t.dropFirst()
        let y = String(body.prefix(4))
        if precision >= 11 {
            let parts = body.prefix(10).split(separator: "-")
            if parts.count == 3, let m = Int(parts[1]), let d = Int(parts[2]), m > 0, d > 0 {
                let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
                return "\(months[m - 1]) \(d), \(y)"
            }
        }
        return y
    }
}

// MARK: - FEC aggregation

enum FECSummary {
    static let conduits: [String: String] = ["C00401224": "Dem. (via ActBlue)", "C00694323": "Rep. (via WinRed)"]

    static func party(_ r: [String: Any]) -> String {
        let cid = r["committee_id"] as? String ?? ""
        if let c = conduits[cid] { return c }
        let c = r["committee"] as? [String: Any] ?? [:]
        switch (c["party"] as? String ?? "").uppercased() {
        case "DEM": return "Democratic"
        case "REP": return "Republican"
        case "LIB": return "Libertarian"
        case "GRE": return "Green"
        case "IND": return "Independent"
        case "": break
        default: return (c["party_full"] as? String)?.capitalized ?? "Other party"
        }
        let type = c["committee_type_full"] as? String ?? ""
        return type.isEmpty ? "No party listed" : "No party listed (\(type.components(separatedBy: " - ").first ?? type))"
    }

    static func recipient(_ r: [String: Any]) -> String {
        let cname = ((r["committee"] as? [String: Any])?["name"] as? String) ?? "?"
        if let memo = r["memo_text"] as? String, conduits[r["committee_id"] as? String ?? ""] != nil,
           let range = memo.range(of: "EARMARKED FOR ") {
            var rest = String(memo[range.upperBound...])
            if let p = rest.range(of: " (") { rest = String(rest[..<p.lowerBound]) }
            return rest.capitalized + " (via \(cname.capitalized))"
        }
        return cname.capitalized
    }

    private static func amt(_ r: [String: Any]) -> Double {
        if let d = r["contribution_receipt_amount"] as? Double { return d }
        if let i = r["contribution_receipt_amount"] as? Int { return Double(i) }
        return 0
    }

    private static func normName(_ s: String) -> String {
        return s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).uppercased()
            .trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ".", with: "")
    }

    /// Keeps records whose first+last name actually match (FEC's text search is fuzzy: "Jay" also finds "Jaydip").
    static func filter(_ results: [[String: Any]], person: (String, String)) -> [[String: Any]] {
        let wantFirst = normName(person.0), wantLast = normName(person.1)
        return results.filter { r in
            var last = normName(r["contributor_last_name"] as? String ?? "")
            var first = normName(r["contributor_first_name"] as? String ?? "")
            if last.isEmpty || first.isEmpty, let full = r["contributor_name"] as? String {
                let parts = full.split(separator: ",", maxSplits: 1).map { normName(String($0)) }
                if parts.count == 2 { last = parts[0]; first = parts[1] }
            }
            let firstTok = first.split(separator: " ").first.map(String.init) ?? first
            let lastOK = last == wantLast || last.hasPrefix(wantLast + " ") || last.hasSuffix(" " + wantLast) || last.replacingOccurrences(of: "-", with: " ").split(separator: " ").contains(Substring(wantLast))
            let firstOK = firstTok == wantFirst || (wantFirst.count == 1 && firstTok.hasPrefix(wantFirst))
            return lastOK && firstOK
        }
    }

    static func rows(results all: [[String: Any]], person: (String, String)?, totalCount: Int) -> [[String: Any]] {
        let results = person.map { filter(all, person: $0) } ?? all
        guard !results.isEmpty else { return [] }
        var rows: [[String: Any]] = []
        if let p = person {
            // Group by donor identity (name + employer + state) — same-name people are kept apart.
            var groups: [String: [[String: Any]]] = [:]
            var order: [String] = []
            for r in results {
                let emp = normName(r["contributor_employer"] as? String ?? "")
                let st = r["contributor_state"] as? String ?? ""
                let k = emp + "|" + st
                if groups[k] == nil { order.append(k) }
                groups[k, default: []].append(r)
            }
            let sortedKeys = order.sorted { (groups[$0]?.count ?? 0) > (groups[$1]?.count ?? 0) }
            rows.append(["k": "text", "t": "\(results.count) itemized contributions under “\(p.0.capitalized) \(p.1.capitalized)” in the latest \(min(all.count, 100)) FEC records since 2015. FEC matches by name: check employer and city — they may be different people."])
            for k in sortedKeys.prefix(3) {
                let g = groups[k] ?? []
                let r0 = g[0]
                let emp = (r0["contributor_employer"] as? String ?? "").capitalized
                let occ = (r0["contributor_occupation"] as? String ?? "").capitalized
                let loc = [(r0["contributor_city"] as? String)?.capitalized, r0["contributor_state"] as? String].compactMap { $0 }.joined(separator: ", ")
                let sum = g.filter { ($0["memo_code"] as? String) != "X" }.reduce(0) { $0 + amt($1) }
                let head = [emp.isEmpty ? "Employer not listed" : emp, occ].filter { !$0.isEmpty }.joined(separator: " · ")
                rows.append(["k": "sub", "t": head, "meta": "\(loc) · \(g.count) gifts · \(WhoLookup.money(sum))"])
                rows += breakdown(g)
            }
            if sortedKeys.count > 3 { rows.append(["k": "text", "t": "+ \(sortedKeys.count - 3) more donor profiles with this name on FEC."]) }
        } else {
            rows.append(["k": "text", "t": "Latest \(results.count) of \(totalCount) itemized contributions by people listing this employer. Employees’ giving, not the organization’s own."])
            rows += breakdown(results)
        }
        return rows
    }

    private static func breakdown(_ g: [[String: Any]]) -> [[String: Any]] {
        var rows: [[String: Any]] = []
        let counted = g.filter { ($0["memo_code"] as? String) != "X" }
        var byParty: [String: (Double, Int)] = [:]
        var byRecipient: [String: (Double, Int)] = [:]
        for r in counted {
            let a = amt(r)
            let p = party(r); byParty[p] = ((byParty[p]?.0 ?? 0) + a, (byParty[p]?.1 ?? 0) + 1)
            let rc = recipient(r); byRecipient[rc] = ((byRecipient[rc]?.0 ?? 0) + a, (byRecipient[rc]?.1 ?? 0) + 1)
        }
        let total = max(1, counted.reduce(0) { $0 + amt($1) })
        for (p, v) in byParty.sorted(by: { $0.value.0 > $1.value.0 }) {
            rows.append(["k": "bar", "label": p, "val": "\(WhoLookup.money(v.0)) · \(v.1)", "frac": v.0 / total,
                         "tone": p.hasPrefix("Dem") ? "d" : (p.hasPrefix("Rep") ? "r" : "o")])
        }
        let topR = byRecipient.sorted(by: { $0.value.0 > $1.value.0 }).prefix(4)
        if !topR.isEmpty {
            rows.append(["k": "kv", "label": "Top recipients", "items": topR.map { ["t": "\($0.key) \(WhoLookup.money($0.value.0))"] }])
        }
        for r in g.prefix(3) {
            let date = r["contribution_receipt_date"] as? String ?? ""
            let u = (r["pdf_url"] as? String) ?? "https://www.fec.gov/data/receipts/individual-contributions/"
            rows.append(["k": "link", "t": "\(WhoLookup.money(amt(r))) to \(recipient(r))",
                         "sub": [String(date.prefix(10)), (r["contributor_occupation"] as? String)?.capitalized].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "),
                         "u": u])
        }
        return rows
    }
}

// MARK: - News parsing

struct NewsItem {
    var title: String
    var outlet: String
    var url: String
    var date: Date?
}

struct NewsAccumulator {
    private(set) var items: [NewsItem] = []
    private var seen = Set<String>()
    var sourcesOK: [String] = []
    var failed: [String] = []

    mutating func add(_ list: [NewsItem]) {
        for it in list {
            let k = String(it.title.lowercased().filter { $0.isLetter || $0.isNumber }.prefix(60))
            guard !k.isEmpty, !seen.contains(k) else { continue }
            seen.insert(k)
            items.append(it)
        }
    }

    /// Drops the entity's own outlet (an org's own site is not a "media appearance").
    func rows(excludingOutlets own: Set<String>, host: String?) -> ([[String: Any]], Int) {
        let items = self.items.filter { i in
            if own.contains(WikiMatch.norm(i.outlet)) { return false }
            if let h = host, let uh = URL(string: i.url)?.host, uh == h || uh.hasSuffix("." + h) { return false }
            if let h = host, i.outlet == h { return false }
            return true
        }
        let excluded = self.items.count - items.count
        guard !items.isEmpty else { return ([], excluded) }
        var rows: [[String: Any]] = []
        var counts: [String: Int] = [:]
        for i in items { counts[i.outlet, default: 0] += 1 }
        let top = counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
        let maxC = Double(top.first?.value ?? 1)
        rows.append(["k": "sub", "t": "\(items.count) articles · \(counts.count) outlets", "meta": "by outlet"])
        for (o, c) in top.prefix(8) { rows.append(["k": "bar", "label": o, "val": "\(c)", "frac": Double(c) / maxC, "tone": "n"]) }
        if top.count > 8 { rows.append(["k": "text", "t": "+ \(top.count - 8) more outlets: " + top.dropFirst(8).prefix(12).map { $0.key }.joined(separator: ", ")]) }
        rows.append(["k": "sub", "t": "Recent headlines"])
        let df = DateFormatter(); df.dateFormat = "MMM d"
        let sorted = items.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
        for i in sorted.prefix(25) {
            rows.append(["k": "link", "t": i.title, "u": i.url, "sub": i.outlet + (i.date.map { " · " + df.string(from: $0) } ?? "")])
        }
        return (rows, excluded)
    }
}

enum RSSNews {
    enum Source { case google, bing }

    static func parse(_ data: Data, source: Source) -> [NewsItem] {
        let p = RSSParser()
        let x = XMLParser(data: data)
        x.delegate = p
        x.parse()
        let rfc = DateFormatter()
        rfc.locale = Locale(identifier: "en_US_POSIX")
        rfc.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return p.items.compactMap { d in
            guard var title = d["title"], var link = d["link"], !title.isEmpty else { return nil }
            var outlet = d["source"] ?? d["News:Source"] ?? ""
            if source == .google, !outlet.isEmpty, title.hasSuffix(" - " + outlet) {
                title = String(title.dropLast(outlet.count + 3))
            }
            if source == .bing, let c = URLComponents(string: link), let real = c.queryItems?.first(where: { $0.name == "url" })?.value {
                link = real
            }
            if outlet.isEmpty, let h = URL(string: link)?.host { outlet = h.replacingOccurrences(of: "www.", with: "") }
            guard link.hasPrefix("http") else { return nil }
            return NewsItem(title: title, outlet: outlet, url: link, date: d["pubDate"].flatMap { rfc.date(from: $0) })
        }
    }
}

private final class RSSParser: NSObject, XMLParserDelegate {
    var items: [[String: String]] = []
    private var cur: [String: String]?
    private var text = ""
    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName q: String?, attributes: [String: String] = [:]) {
        if name == "item" { cur = [:] }
        text = ""
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }
    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) { text += String(data: CDATABlock, encoding: .utf8) ?? "" }
    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName q: String?) {
        if name == "item" { if let c = cur { items.append(c) }; cur = nil; return }
        let key = q ?? name
        if cur != nil, ["title", "link", "pubDate", "source", "News:Source"].contains(key) {
            cur?[key] = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
}

enum GDELTNews {
    static func parse(_ data: Data) -> [NewsItem] {
        guard let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let arts = j["articles"] as? [[String: Any]] else { return [] }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return arts.compactMap { a in
            guard let t = a["title"] as? String, let u = a["url"] as? String, (a["language"] as? String ?? "English") == "English" else { return nil }
            let dom = (a["domain"] as? String ?? URL(string: u)?.host ?? "").replacingOccurrences(of: "www.", with: "")
            return NewsItem(title: t, outlet: dom, url: u, date: (a["seendate"] as? String).flatMap { f.date(from: $0) })
        }
    }
}
