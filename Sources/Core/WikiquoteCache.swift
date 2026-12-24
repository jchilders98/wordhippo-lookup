import Foundation

struct WikiquoteCacheEntry: Codable, Equatable {
    var page: WikiquotePage
    var date: Date
}

/// In-memory + on-disk cache of parsed Wikiquote pages, same shape as ResultCache.
final class WikiquoteCache {
    private var entries: [String: WikiquoteCacheEntry] = [:]
    private let lock = NSLock()
    private let fileURL: URL?
    private let io = DispatchQueue(label: "wordhippo.wikiquote.cache", qos: .utility)
    private var pendingSave: DispatchWorkItem?
    private let maxEntries = 80
    let ttl: TimeInterval

    init(directory: URL?, ttl: TimeInterval = 7 * 86400) {
        self.ttl = ttl
        if let dir = directory {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            fileURL = dir.appendingPathComponent("wikiquote-v1.json")
        } else {
            fileURL = nil
        }
        if let url = fileURL, let data = try? Data(contentsOf: url),
           let loaded = try? JSONDecoder().decode([String: WikiquoteCacheEntry].self, from: data) {
            entries = loaded
        }
    }

    static func key(_ word: String) -> String { word.lowercased() }

    func get(_ word: String, allowStale: Bool = false) -> WikiquoteCacheEntry? {
        lock.lock(); defer { lock.unlock() }
        guard let e = entries[Self.key(word)] else { return nil }
        if !allowStale && Date().timeIntervalSince(e.date) > ttl { return nil }
        return e
    }

    func put(_ word: String, page: WikiquotePage) {
        lock.lock()
        entries[Self.key(word)] = WikiquoteCacheEntry(page: page, date: Date())
        if entries.count > maxEntries {
            let overflow = entries.count - maxEntries
            let oldest = entries.sorted { $0.value.date < $1.value.date }.prefix(overflow).map { $0.key }
            for k in oldest { entries.removeValue(forKey: k) }
        }
        lock.unlock()
        scheduleSave()
    }

    func clear() {
        lock.lock(); entries = [:]; lock.unlock()
        scheduleSave()
    }

    private func scheduleSave() {
        guard let url = fileURL else { return }
        pendingSave?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            self.lock.lock()
            let snapshot = self.entries
            self.lock.unlock()
            if let data = try? JSONEncoder().encode(snapshot) {
                try? data.write(to: url, options: .atomic)
            }
        }
        pendingSave = work
        io.asyncAfter(deadline: .now() + 1.5, execute: work)
    }
}

/// Offline / timeout fallback: prefer a fresh cache hit, then a stale one.
enum WikiquoteFallback {
    static func resolve(fresh: WikiquoteCacheEntry?, stale: WikiquoteCacheEntry?, networkError: String?) -> (page: WikiquotePage?, message: String?) {
        if let f = fresh { return (f.page, nil) }
        if let s = stale {
            return (s.page, networkError == nil ? nil : "Showing cached Wikiquote results.")
        }
        if let err = networkError { return (nil, err) }
        return (nil, "No Wikiquote results.")
    }
}
