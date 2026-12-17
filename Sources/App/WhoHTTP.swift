import Foundation

/// Small GET client for the "Who is this?" sources with a TTL disk cache keyed by URL
/// (API keys are stripped from the key). Only validated 200 responses are cached.
final class WhoHTTP {
    static let shared = WhoHTTP()
    static let userAgent = "WordHippoLookup/1.3 (macOS personal research tool)"

    private let session: URLSession
    private let dir: URL?
    private var mem: [String: (Date, Data)] = [:]
    private let lock = NSLock()
    private let io = DispatchQueue(label: "who.cache.io", qos: .utility)

    private init() {
        let cfg = URLSessionConfiguration.default
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.timeoutIntervalForRequest = 40
        cfg.httpMaximumConnectionsPerHost = 4
        cfg.httpAdditionalHeaders = ["User-Agent": WhoHTTP.userAgent, "Accept-Encoding": "gzip"]
        session = URLSession(configuration: cfg)
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        dir = caches?.appendingPathComponent("com.jeffchilders.wordhippolookup/who", isDirectory: true)
        if let d = dir {
            try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
            io.async { WhoHTTP.prune(d) }
        }
    }

    /// Prewarm DNS/TLS to the hosts used first.
    func prewarm() {
        for h in ["https://en.wikipedia.org/", "https://news.google.com/", "https://www.wikidata.org/"] {
            guard let u = URL(string: h) else { continue }
            var r = URLRequest(url: u); r.httpMethod = "HEAD"; r.timeoutInterval = 5
            session.dataTask(with: r).resume()
        }
    }

    func clear() {
        lock.lock(); mem = [:]; lock.unlock()
        guard let d = dir else { return }
        io.async {
            for f in (try? FileManager.default.contentsOfDirectory(at: d, includingPropertiesForKeys: nil)) ?? [] {
                try? FileManager.default.removeItem(at: f)
            }
        }
    }

    private static func prune(_ d: URL) {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: d, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let cutoff = Date().addingTimeInterval(-30 * 86400)
        for f in files {
            let m = (try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
            if m < cutoff { try? fm.removeItem(at: f) }
        }
    }

    static func cacheKey(_ url: URL) -> String {
        guard var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url.absoluteString }
        c.queryItems = c.queryItems?.filter { $0.name != "api_key" }
        return c.string ?? url.absoluteString
    }

    private static func fnv(_ s: String) -> String {
        var h: UInt64 = 0xcbf29ce484222325
        for b in s.utf8 { h ^= UInt64(b); h = h &* 0x100000001b3 }
        return String(h, radix: 16)
    }

    /// GET with cache. `ttl` seconds; `validate` decides whether a 200 body is worth caching / returning.
    /// Calls back on the main queue with (data, fromCache) or an error string.
    func get(_ url: URL, ttl: TimeInterval, timeout: TimeInterval = 12,
             validate: @escaping (Data) -> Bool = { _ in true },
             completion: @escaping (Result<Data, WhoError>) -> Void) {
        let key = WhoHTTP.cacheKey(url)
        let file = dir?.appendingPathComponent(WhoHTTP.fnv(key) + ".bin")
        lock.lock()
        let m = mem[key]
        lock.unlock()
        if let (d, data) = m, Date().timeIntervalSince(d) < ttl {
            DispatchQueue.main.async { completion(.success(data)) }
            return
        }
        io.async { [weak self] in
            guard let self = self else { return }
            if let f = file,
               let attrs = try? FileManager.default.attributesOfItem(atPath: f.path),
               let mod = attrs[.modificationDate] as? Date, Date().timeIntervalSince(mod) < ttl,
               let data = try? Data(contentsOf: f) {
                self.lock.lock(); self.mem[key] = (mod, data); self.lock.unlock()
                DispatchQueue.main.async { completion(.success(data)) }
                return
            }
            var req = URLRequest(url: url)
            req.timeoutInterval = timeout
            let t0 = Date()
            self.session.dataTask(with: req) { data, resp, err in
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                DebugLog.log("who GET \(url.host ?? "") \(code) \(Int(Date().timeIntervalSince(t0) * 1000))ms \(data?.count ?? 0)B")
                if let err = err as? URLError {
                    DispatchQueue.main.async { completion(.failure(err.code == .timedOut ? .timeout : .network(err.localizedDescription))) }
                    return
                }
                guard let data = data else { DispatchQueue.main.async { completion(.failure(.network("no data"))) }; return }
                if code == 429 { DispatchQueue.main.async { completion(.failure(.rateLimited)) }; return }
                guard code == 200 else { DispatchQueue.main.async { completion(.failure(.http(code))) }; return }
                guard validate(data) else { DispatchQueue.main.async { completion(.failure(.invalid)) }; return }
                self.lock.lock(); self.mem[key] = (Date(), data); self.lock.unlock()
                if let f = file { self.io.async { try? data.write(to: f, options: .atomic) } }
                DispatchQueue.main.async { completion(.success(data)) }
            }.resume()
        }
    }

    func getJSON(_ url: URL, ttl: TimeInterval, timeout: TimeInterval = 12,
                 completion: @escaping (Result<Any, WhoError>) -> Void) {
        get(url, ttl: ttl, timeout: timeout, validate: { (try? JSONSerialization.jsonObject(with: $0)) != nil }) { r in
            switch r {
            case .success(let d):
                if let j = try? JSONSerialization.jsonObject(with: d) { completion(.success(j)) } else { completion(.failure(.invalid)) }
            case .failure(let e): completion(.failure(e))
            }
        }
    }
}

enum WhoError: Error {
    case network(String), http(Int), timeout, rateLimited, invalid
    var message: String {
        switch self {
        case .network(let s): return "Network error: \(s)"
        case .http(let c): return "HTTP \(c)"
        case .timeout: return "Timed out"
        case .rateLimited: return "Rate-limited"
        case .invalid: return "Unexpected response"
        }
    }
}

/// URL builder helpers.
enum WhoURL {
    static func make(_ base: String, _ items: [(String, String)]) -> URL? {
        guard var c = URLComponents(string: base) else { return nil }
        if !items.isEmpty { c.queryItems = items.map { URLQueryItem(name: $0.0, value: $0.1) } }
        // URLComponents leaves "+" alone; encode it so FEC/Google see a literal plus.
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return c.url
    }
    static func path(_ s: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#")
        return s.replacingOccurrences(of: " ", with: "_").addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }
}
