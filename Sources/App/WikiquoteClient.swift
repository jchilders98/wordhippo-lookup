import Foundation

/// Background Wikiquote fetch. Started as soon as a lookup is presented so
/// the Wikiquote tab is usually warm by the time the user clicks it.
///
/// Order: curated topic page (redirects followed) → WordHippo synonym topic
/// pages → ranked general search with TV/film pages filtered out.
final class WikiquoteClient {
    static let shared = WikiquoteClient()
    static let userAgent = "WordHippoLookup/1.4 (macOS personal research tool)"

    private let session: URLSession
    private let cache: WikiquoteCache
    private let lock = NSLock()
    private var inflight: [String: [(Result<WikiquotePage, String>) -> Void]] = [:]
    private var pendingSynonyms: [String: [String]] = [:]
    private var synonymWaiters: [String: () -> Void] = [:]

    init(cacheDirectory: URL? = nil) {
        let cfg = URLSessionConfiguration.default
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.timeoutIntervalForRequest = 12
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
        let waiter = synonymWaiters.removeValue(forKey: key)
        lock.unlock()
        waiter?()
    }

    /// Non-blocking. Completions run on the main queue.
    func fetch(word: String, synonyms: [String] = [], completion: @escaping (Result<WikiquotePage, String>) -> Void) {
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
        lock.unlock()

        lookupTopic(title: word) { [weak self] page in
            guard let self = self else { return }
            if let page = page, WikiquoteResolver.isCuratedTopicPage(page) {
                self.succeed(key: key, word: word, page: page)
                return
            }
            self.afterTopicMiss(word: word, key: key)
        }
    }

    private func afterTopicMiss(word: String, key: String) {
        lock.lock()
        let ready = pendingSynonyms[key] ?? []
        lock.unlock()
        if !ready.isEmpty {
            trySynonyms(word: word, key: key, synonyms: ready)
            return
        }
        // Wait briefly for WordHippo synonyms without blocking the WordHippo tab.
        let resume: () -> Void = { [weak self] in
            guard let self = self else { return }
            self.lock.lock()
            guard self.synonymWaiters[key] != nil else { self.lock.unlock(); return }
            let syn = self.pendingSynonyms[key] ?? []
            self.synonymWaiters.removeValue(forKey: key)
            self.lock.unlock()
            self.trySynonyms(word: word, key: key, synonyms: syn)
        }
        lock.lock()
        synonymWaiters[key] = resume
        lock.unlock()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.2, execute: resume)
    }

    private func trySynonyms(word: String, key: String, synonyms: [String]) {
        let syns = WikiquoteResolver.topSynonyms(synonyms, excluding: word)
        trySynonym(word: word, key: key, synonyms: syns, index: 0)
    }

    private func trySynonym(word: String, key: String, synonyms: [String], index: Int) {
        if index >= synonyms.count {
            searchFallback(word: word, key: key)
            return
        }
        let syn = synonyms[index]
        lookupTopic(title: syn) { [weak self] page in
            guard let self = self else { return }
            if var page = page, WikiquoteResolver.isCuratedTopicPage(page) {
                page = WikiquoteResolver.annotate(page, query: word, usedSynonym: syn)
                self.succeed(key: key, word: word, page: page)
                return
            }
            self.trySynonym(word: word, key: key, synonyms: synonyms, index: index + 1)
        }
    }

    private func searchFallback(word: String, key: String) {
        guard let search = WikiquoteParser.searchURL(query: word) else {
            finish(key: key, result: offlineFallback(word: word, error: "No Wikiquote page for this word."))
            return
        }
        get(search) { [weak self] result in
            guard let self = self else { return }
            guard case .success(let data) = result else {
                let err: String
                if case .failure(let e) = result { err = e } else { err = "Couldn’t reach Wikiquote." }
                self.finish(key: key, result: self.offlineFallback(word: word, error: err))
                return
            }
            let hits = WikiquoteParser.parseSearchHits(data)
            let titles = hits.map { $0.title }
            guard !titles.isEmpty, let catURL = WikiquoteParser.categoriesURL(titles: titles) else {
                self.finish(key: key, result: self.offlineFallback(word: word, error: "No Wikiquote page for this word."))
                return
            }
            self.get(catURL) { catResult in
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
                self.fetchFirstUsable(word: word, key: key, titles: ranked.map { $0.title }, index: 0)
            }
        }
    }

    private func fetchFirstUsable(word: String, key: String, titles: [String], index: Int) {
        if index >= titles.count {
            finish(key: key, result: offlineFallback(word: word, error: "No Wikiquote quotes for this word."))
            return
        }
        lookupTopic(title: titles[index]) { [weak self] page in
            guard let self = self else { return }
            if let page = page, !page.missing, !page.quotes.isEmpty, !WikiquoteResolver.isNoisyTitle(page.title) {
                self.succeed(key: key, word: word, page: page)
                return
            }
            self.fetchFirstUsable(word: word, key: key, titles: titles, index: index + 1)
        }
    }

    /// Exact title lookup; MediaWiki `redirects=1` follows Happy → Happiness, Hubris → Arrogance.
    private func lookupTopic(title: String, completion: @escaping (WikiquotePage?) -> Void) {
        guard let url = WikiquoteParser.pageURLRequest(title: title) else {
            completion(nil); return
        }
        get(url) { result in
            if case .success(let data) = result {
                completion(WikiquoteParser.parsePage(data))
            } else {
                completion(nil)
            }
        }
    }

    private func succeed(key: String, word: String, page: WikiquotePage) {
        cache.put(word, page: page)
        finish(key: key, result: .success(page))
    }

    private func offlineFallback(word: String, error: String) -> Result<WikiquotePage, String> {
        let stale = cache.get(word, allowStale: true)
        let resolved = WikiquoteFallback.resolve(fresh: nil, stale: stale, networkError: error)
        if let page = resolved.page { return .success(page) }
        return .failure(resolved.message ?? error)
    }

    private func finish(key: String, result: Result<WikiquotePage, String>) {
        lock.lock()
        let waiters = inflight.removeValue(forKey: key) ?? []
        synonymWaiters.removeValue(forKey: key)
        lock.unlock()
        DispatchQueue.main.async {
            for w in waiters { w(result) }
        }
    }

    private func get(_ url: URL, completion: @escaping (Result<Data, String>) -> Void) {
        var req = URLRequest(url: url)
        req.timeoutInterval = 12
        session.dataTask(with: req) { data, resp, err in
            if let err = err as? URLError {
                let msg = (err.code == .timedOut) ? "Wikiquote timed out."
                    : (err.code == .notConnectedToInternet || err.code == .networkConnectionLost)
                    ? "You appear to be offline."
                    : "Couldn’t reach Wikiquote."
                completion(.failure(msg))
                return
            }
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard code == 200, let data = data else {
                completion(.failure("Wikiquote returned HTTP \(code)."))
                return
            }
            completion(.success(data))
        }.resume()
    }
}
