import Foundation

struct EtymologyCacheEntry: Codable, Equatable {
    var entry: EtymologyEntry
    var date: Date
}

/// In-memory + on-disk cache of parsed Wiktionary etymologies.
final class EtymologyCache {
    private var entries: [String: EtymologyCacheEntry] = [:]
    private let lock = NSLock()
    private let fileURL: URL?
    private let io = DispatchQueue(label: "wordhippo.etymology.cache", qos: .utility)
    private var pendingSave: DispatchWorkItem?
    private let maxEntries = 80
    let ttl: TimeInterval

    init(directory: URL?, ttl: TimeInterval = 14 * 86400) {
        self.ttl = ttl
        if let dir = directory {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            fileURL = dir.appendingPathComponent("etymology-v1.json")
        } else {
            fileURL = nil
        }
        if let url = fileURL, let data = try? Data(contentsOf: url),
           let loaded = try? JSONDecoder().decode([String: EtymologyCacheEntry].self, from: data) {
            entries = loaded
        }
    }

    static func key(_ word: String) -> String { EtymologyQuery.lookupWord(word) }

    func get(_ word: String, allowStale: Bool = false) -> EtymologyCacheEntry? {
        lock.lock(); defer { lock.unlock() }
        guard let e = entries[Self.key(word)] else { return nil }
        if !allowStale && Date().timeIntervalSince(e.date) > ttl { return nil }
        return e
    }

    func put(_ word: String, entry: EtymologyEntry) {
        lock.lock()
        entries[Self.key(word)] = EtymologyCacheEntry(entry: entry, date: Date())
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

enum EtymologyFallback {
    static func resolve(fresh: EtymologyCacheEntry?, stale: EtymologyCacheEntry?) -> EtymologyEntry? {
        if let f = fresh { return f.entry }
        if let s = stale { return s.entry }
        return nil
    }
}
