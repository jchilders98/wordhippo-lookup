import Foundation

struct CacheEntry: Codable {
    var events: [ResultEvent]
    var date: Date
}

/// Small in-memory + on-disk cache of parsed results. Cached results render instantly; the
/// controller then refreshes them silently in the background.
final class ResultCache {
    private var entries: [String: CacheEntry] = [:]
    private let lock = NSLock()
    private let fileURL: URL?
    private let io = DispatchQueue(label: "wordhippo.cache.io", qos: .utility)
    private var pendingSave: DispatchWorkItem?
    private let maxEntries = 150

    init(directory: URL?) {
        if let dir = directory {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            fileURL = dir.appendingPathComponent("results-v1.json")
        } else {
            fileURL = nil
        }
        if let url = fileURL, let data = try? Data(contentsOf: url),
           let loaded = try? JSONDecoder().decode([String: CacheEntry].self, from: data) {
            entries = loaded
        }
    }

    func get(_ key: String) -> CacheEntry? {
        lock.lock(); defer { lock.unlock() }
        return entries[key]
    }

    func put(_ key: String, events: [ResultEvent]) {
        lock.lock()
        entries[key] = CacheEntry(events: events, date: Date())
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
