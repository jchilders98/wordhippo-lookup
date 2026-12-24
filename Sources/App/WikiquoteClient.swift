import Foundation

/// Background Wikiquote fetch. Started as soon as a lookup is presented so
/// the Wikiquote tab is usually warm by the time the user clicks it.
///
/// Order: curated topic page (redirects followed) → WordHippo synonym topic
/// pages → ranked general search with TV/film pages filtered out.
/// Every completion runs on the main queue. A 7 s cap ends the whole chain.
final class WikiquoteClient {
    static let shared = WikiquoteClient()
    static let userAgent = "WordHippoLookup/1.4 (macOS personal research tool)"

    private let session: URLSession
    private let cache: WikiquoteCache
    private let lock = NSLock()
    private var inflight: [String: [(Result<WikiquotePage, WikiquoteError>) -> Void]] = [:]
    private var pendingSynonyms: [String: [String]] = [:]
    private var gates: [String: WikiquoteSynonymGate] = [:]
    private var generations: [String: Int] = [:]

    init(cacheDirectory: URL? = nil) {
        let cfg = URLSessionConfiguration.default
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.timeoutIntervalForRequest = WikiquoteFetchLimits.requestTimeout
        cfg.timeoutIntervalForResource = WikiquoteFetchLimits.totalTimeout
        cfg.httpAdditionalHeaders = ["User-Agent": WikiquoteClient.userAgent, "Accept": "application/json"]
        session = URLSession(configuration: cfg)
        let dir = cacheDirectory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("com.jeffchilders.wordhippolookup/wikiquote", isDirectory: true)
        cache = WikiquoteCache(directory: dir)
    }

    func clearCache() { cache.clear() }

    /// WordHippo synonyms arrived (cache or live stream). Never blocks the WordHippo tab.
    func provideSynonyms(word: String, synonyms: [String]) {
        let key = WikiquoteCache.key(word)
        let top = WikiquoteResolver.topSynonyms(synonyms, excluding: word)
        guard !top.isEmpty else { return }
        lock.lock()
        pendingSynonyms[key] = top
        let gate = gates[key]
        let gen = generations[key] ?? 0
        lock.unlock()
        if let won = gate?.provide(top) {
            trySynonyms(word: word, key: key, synonyms: won, gen: gen)
        }
    }

    /// Non-blocking. Completions run on the main queue.
    /// A second call for the same in-flight word attaches to the existing fetch.
    func fetch(word: String, synonyms: [String] = [], completion: @escaping (Result<WikiquotePage, WikiquoteError>) -> Void) {
        let key = WikiquoteCache.key(word)
        if let hit = cache.get(word) {
            DispatchQueue.main.async { completion(.success(hit.page)) }
            return
        }
        if !synonyms.isEmpty { provideSynonyms(word: word, synonyms: synonyms) }
        lock.lock()
        if inflight[key] != nil {
            inflight[key]?.append(completion)
            lock.unlock()
            return
        }
        inflight[key] = [completion]
        let gen = (generations[key] ?? 0) + 1
        generations[key] = gen
        let gate = WikiquoteSynonymGate()
        gates[key] = gate
        lock.unlock()

        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + WikiquoteFetchLimits.totalTimeout) { [weak self] in
            self?.timeoutIfCurrent(word: word, key: key, gen: gen)
        }

        lookupTopic(title: word) { [weak self] page in
            guard let self = self, self.isCurrent(key: key, gen: gen) else { return }
            if let page = page, WikiquoteResolver.isCuratedTopicPage(page) {
                self.succeed(key: key, word: word, page: page, gen: gen)
                return
            }
            self.afterTopicMiss(word: word, key: key, gen: gen)
        }
    }

    private func afterTopicMiss(word: String, key: String, gen: Int) {
        lock.lock()
        let ready = pendingSynonyms[key] ?? []
        let gate = gates[key]
        lock.unlock()
        if !ready.isEmpty {
            trySynonyms(word: word, key: key, synonyms: ready, gen: gen)
            return
        }
        gate?.beginWait()
        // Synonyms may have arrived between the empty check and beginWait.
        lock.lock()
        let late = pendingSynonyms[key] ?? []
        lock.unlock()
        if !late.isEmpty, let won = gate?.provide(late) {
            trySynonyms(word: word, key: key, synonyms: won, gen: gen)
            return
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + WikiquoteFetchLimits.synonymWait) { [weak self] in
            guard let self = self, self.isCurrent(key: key, gen: gen) else { return }
            if let syn = gate?.timeout() {
                self.trySynonyms(word: word, key: key, synonyms: syn, gen: gen)
            }
        }
    }

    private func trySynonyms(word: String, key: String, synonyms: [String], gen: Int) {
        let syns = WikiquoteResolver.topSynonyms(synonyms, excluding: word)
        trySynonym(word: word, key: key, synonyms: syns, index: 0, gen: gen)
    }

    private func trySynonym(word: String, key: String, synonyms: [String], index: Int, gen: Int) {
        guard isCurrent(key: key, gen: gen) else { return }
        if index >= synonyms.count {
            searchFallback(word: word, key: key, gen: gen)
            return
        }
        let syn = synonyms[index]
        lookupTopic(title: syn) { [weak self] page in
            guard let self = self, self.isCurrent(key: key, gen: gen) else { return }
            if var page = page, WikiquoteResolver.isCuratedTopicPage(page) {
                page = WikiquoteResolver.annotate(page, query: word, usedSynonym: syn)
                self.succeed(key: key, word: word, page: page, gen: gen)
                return
            }
            self.trySynonym(word: word, key: key, synonyms: synonyms, index: index + 1, gen: gen)
        }
    }

    private func searchFallback(word: String, key: String, gen: Int) {
        guard let search = WikiquoteParser.searchURL(query: word) else {
            finish(key: key, gen: gen, result: offlineFallback(word: word, error: .noPage))
            return
        }
        get(search) { [weak self] result in
            guard let self = self, self.isCurrent(key: key, gen: gen) else { return }
            guard case .success(let data) = result else {
                let err: WikiquoteError
                if case .failure(let e) = result { err = e } else { err = .network("Couldn’t reach Wikiquote.") }
                self.finish(key: key, gen: gen, result: self.offlineFallback(word: word, error: err))
                return
            }
            let hits = WikiquoteParser.parseSearchHits(data)
            let titles = Array(hits.map { $0.title }.prefix(6))
            guard !titles.isEmpty, let catURL = WikiquoteParser.categoriesURL(titles: titles) else {
                self.finish(key: key, gen: gen, result: self.offlineFallback(word: word, error: .noPage))
                return
            }
            self.get(catURL) { catResult in
                guard self.isCurrent(key: key, gen: gen) else { return }
                var rankedHits = hits
                if case .success(let catData) = catResult {
                    let cats = WikiquoteParser.parseCategories(catData)
                    rankedHits = hits.map { h in
                        var x = h
                        x.categories = cats[h.title] ?? []
                        return x
                    }
                }
                let ranked = WikiquoteResolver.rankSearchHits(rankedHits, query: word)
                self.fetchFirstUsable(word: word, key: key, titles: Array(ranked.map { $0.title }.prefix(4)), index: 0, gen: gen)
            }
        }
    }

    private func fetchFirstUsable(word: String, key: String, titles: [String], index: Int, gen: Int) {
        guard isCurrent(key: key, gen: gen) else { return }
        if index >= titles.count {
            finish(key: key, gen: gen, result: offlineFallback(word: word, error: .noQuotes))
            return
        }
        lookupTopic(title: titles[index]) { [weak self] page in
            guard let self = self, self.isCurrent(key: key, gen: gen) else { return }
            if let page = page, !page.missing, !page.quotes.isEmpty, !WikiquoteResolver.isNoisyTitle(page.title) {
                self.succeed(key: key, word: word, page: page, gen: gen)
                return
            }
            self.fetchFirstUsable(word: word, key: key, titles: titles, index: index + 1, gen: gen)
        }
    }

    /// Exact title lookup; MediaWiki `redirects=1` follows Happy → Happiness, Hubris → Arrogance.
    private func lookupTopic(title: String, completion: @escaping (WikiquotePage?) -> Void) {
        guard let url = WikiquoteParser.pageURLRequest(title: title) else {
            DispatchQueue.main.async { completion(nil) }
            return
        }
        get(url) { result in
            if case .success(let data) = result {
                completion(WikiquoteParser.parsePage(data))
            } else {
                completion(nil)
            }
        }
    }

    private func succeed(key: String, word: String, page: WikiquotePage, gen: Int) {
        cache.put(word, page: page)
        finish(key: key, gen: gen, result: .success(page))
    }

    private func offlineFallback(word: String, error: WikiquoteError) -> Result<WikiquotePage, WikiquoteError> {
        let stale = cache.get(word, allowStale: true)
        let resolved = WikiquoteFallback.resolve(fresh: nil, stale: stale, networkError: error.message)
        if let page = resolved.page { return .success(page) }
        if let msg = resolved.message { return .failure(WikiquoteError.from(message: msg)) }
        return .failure(error)
    }

    private func timeoutIfCurrent(word: String, key: String, gen: Int) {
        guard isCurrent(key: key, gen: gen) else { return }
        finish(key: key, gen: gen, result: offlineFallback(word: word, error: .timeout))
    }

    private func isCurrent(key: String, gen: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return generations[key] == gen && inflight[key] != nil
    }

    private func finish(key: String, gen: Int, result: Result<WikiquotePage, WikiquoteError>) {
        lock.lock()
        guard generations[key] == gen else { lock.unlock(); return }
        let waiters = inflight.removeValue(forKey: key) ?? []
        gates.removeValue(forKey: key)
        lock.unlock()
        DispatchQueue.main.async {
            for w in waiters { w(result) }
        }
    }

    private func get(_ url: URL, completion: @escaping (Result<Data, WikiquoteError>) -> Void) {
        var req = URLRequest(url: url)
        req.timeoutInterval = WikiquoteFetchLimits.requestTimeout
        session.dataTask(with: req) { data, resp, err in
            let done: (Result<Data, WikiquoteError>) -> Void = { result in
                DispatchQueue.main.async { completion(result) }
            }
            if let err = err as? URLError {
                done(.failure(WikiquoteError.from(urlError: err)))
                return
            }
            if err != nil {
                done(.failure(.network("Couldn’t reach Wikiquote.")))
                return
            }
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard code == 200, let data = data else {
                done(.failure(.http(code)))
                return
            }
            done(.success(data))
        }.resume()
    }
}
