import Foundation

/// Background Wiktionary etymology fetch. Started with a lookup so the
/// Etymology tab is usually warm before it is clicked. Never blocks WordHippo.
final class EtymologyClient {
    static let shared = EtymologyClient()
    static let userAgent = "WordHippoLookup/1.5 (macOS personal research tool)"

    private let session: URLSession
    private let cache: EtymologyCache
    private let lock = NSLock()
    private var inflight: [String: [(EtymologyEntry) -> Void]] = [:]

    init(cacheDirectory: URL? = nil) {
        let cfg = URLSessionConfiguration.default
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.timeoutIntervalForRequest = EtymologyFetchLimits.requestTimeout
        cfg.timeoutIntervalForResource = EtymologyFetchLimits.totalTimeout
        cfg.httpAdditionalHeaders = ["User-Agent": EtymologyClient.userAgent, "Accept": "application/json"]
        session = URLSession(configuration: cfg)
        let dir = cacheDirectory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("com.jeffchilders.wordhippolookup/etymology", isDirectory: true)
        cache = EtymologyCache(directory: dir)
    }

    func clearCache() { cache.clear() }

    func prefetch(word: String) {
        guard EtymologyQuery.isEligible(word) else { return }
        fetch(word: word) { _ in }
    }

    /// Completion is always on the main queue. A miss or network failure yields an empty entry.
    func fetch(word: String, completion: @escaping (EtymologyEntry) -> Void) {
        let key = EtymologyCache.key(word)
        guard EtymologyQuery.isEligible(word) else {
            DispatchQueue.main.async { completion(EtymologyParser.empty(word: word, missing: true)) }
            return
        }
        if let hit = cache.get(word) {
            DispatchQueue.main.async { completion(hit.entry) }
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

        guard let url = EtymologyParser.apiURL(word: key) else {
            finish(key: key, entry: fallback(word: word))
            return
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = EtymologyFetchLimits.requestTimeout
        session.dataTask(with: req) { [weak self] data, _, _ in
            guard let self = self else { return }
            if let data = data {
                let parsed = EtymologyParser.parseAPI(data, word: key)
                self.cache.put(word, entry: parsed)
                self.finish(key: key, entry: parsed)
            } else {
                self.finish(key: key, entry: self.fallback(word: word))
            }
        }.resume()
    }

    private func fallback(word: String) -> EtymologyEntry {
        if let stale = EtymologyFallback.resolve(fresh: nil, stale: cache.get(word, allowStale: true)), !stale.isEmpty {
            return stale
        }
        return EtymologyParser.empty(word: word, missing: true)
    }

    private func finish(key: String, entry: EtymologyEntry) {
        lock.lock()
        let waiters = inflight.removeValue(forKey: key) ?? []
        lock.unlock()
        DispatchQueue.main.async {
            for w in waiters { w(entry) }
        }
    }
}
