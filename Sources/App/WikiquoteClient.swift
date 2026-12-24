import Foundation

/// Background Wikiquote fetch. Started as soon as a lookup is presented so
/// the Wikiquote tab is usually warm by the time the user clicks it.
final class WikiquoteClient {
    static let shared = WikiquoteClient()
    static let userAgent = "WordHippoLookup/1.4 (macOS personal research tool)"

    private let session: URLSession
    private let cache: WikiquoteCache
    private let lock = NSLock()
    private var inflight: [String: [(Result<WikiquotePage, String>) -> Void]] = [:]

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

    /// Non-blocking. Completions run on the main queue.
    func fetch(word: String, completion: @escaping (Result<WikiquotePage, String>) -> Void) {
        let key = WikiquoteCache.key(word)
        if let hit = cache.get(word) {
            DispatchQueue.main.async { completion(.success(hit.page)) }
            return
        }
        lock.lock()
        if inflight[key] != nil {
            inflight[key]?.append(completion)
            lock.unlock()
            return
        }
        inflight[key] = [completion]
        lock.unlock()

        resolveTitle(for: word) { [weak self] title in
            guard let self = self else { return }
            guard let title = title, let url = WikiquoteParser.pageURLRequest(title: title) else {
                self.finish(key: key, result: self.offlineFallback(word: word, error: "No Wikiquote page for this word."))
                return
            }
            self.get(url) { result in
                switch result {
                case .success(let data):
                    let page = WikiquoteParser.parsePage(data)
                    if page.missing || page.quotes.isEmpty {
                        self.finish(key: key, result: self.offlineFallback(word: word, error: "No Wikiquote quotes for this word."))
                    } else {
                        self.cache.put(word, page: page)
                        self.finish(key: key, result: .success(page))
                    }
                case .failure(let err):
                    self.finish(key: key, result: self.offlineFallback(word: word, error: err))
                }
            }
        }
    }

    private func resolveTitle(for word: String, completion: @escaping (String?) -> Void) {
        // Try the selection as a page title first (redirects=1), then search.
        guard let url = WikiquoteParser.pageURLRequest(title: word) else {
            completion(nil); return
        }
        get(url) { [weak self] result in
            guard let self = self else { return }
            if case .success(let data) = result {
                let page = WikiquoteParser.parsePage(data)
                if !page.missing && !page.title.isEmpty {
                    completion(page.title)
                    return
                }
            }
            guard let search = WikiquoteParser.searchURL(query: word) else {
                completion(nil); return
            }
            self.get(search) { r in
                if case .success(let data) = r {
                    completion(WikiquoteParser.parseSearch(data).first)
                } else {
                    completion(nil)
                }
            }
        }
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
