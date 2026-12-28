import Foundation

/// Coordinates the Wikiquote synonym wait so a fetch can never stall.
/// `provide` and `timeout` each resume at most once.
final class WikiquoteSynonymGate {
    private let lock = NSLock()
    private var waiting = false
    private var resumed = false
    private var synonyms: [String] = []

    func reset() {
        lock.lock()
        waiting = false
        resumed = false
        synonyms = []
        lock.unlock()
    }

    func beginWait() {
        lock.lock()
        waiting = true
        resumed = false
        lock.unlock()
    }

    /// Synonyms arrived. Returns the list if this call won the resume race.
    func provide(_ incoming: [String]) -> [String]? {
        lock.lock()
        if !incoming.isEmpty { synonyms = incoming }
        guard waiting, !resumed, !synonyms.isEmpty else { lock.unlock(); return nil }
        resumed = true
        waiting = false
        let out = synonyms
        lock.unlock()
        return out
    }

    /// Wait expired. Returns whatever synonyms are known (possibly empty) if still waiting.
    func timeout() -> [String]? {
        lock.lock()
        guard waiting, !resumed else { lock.unlock(); return nil }
        resumed = true
        waiting = false
        let out = synonyms
        lock.unlock()
        return out
    }

    var isWaiting: Bool {
        lock.lock(); defer { lock.unlock() }
        return waiting && !resumed
    }
}

/// Panel-side Wikiquote tab state. Used to decide whether a click should
/// render immediately or keep the quote-card skeleton.
enum WikiquoteTabPhase: Equatable {
    case idle
    case loading
    case ready
    case empty(String)
    case error(String)

    var showsSkeleton: Bool { self == .loading }

    static func afterClick(pageReady: Bool, error: String?) -> WikiquoteTabPhase {
        if pageReady { return .ready }
        if let error = error, !error.isEmpty { return .error(error) }
        return .loading
    }

    static func afterFetch(success: Bool, quoteCount: Int, error: String?) -> WikiquoteTabPhase {
        if success && quoteCount > 0 { return .ready }
        if success { return .empty("No Wikiquote quotes for this word.") }
        return .error(error ?? "Couldn’t reach Wikiquote.")
    }
}

enum WikiquoteFetchLimits {
    /// Hard cap for the whole topic → synonym → search chain.
    static let totalTimeout: TimeInterval = 7
    static let synonymWait: TimeInterval = 1.2
    static let requestTimeout: TimeInterval = 6
}
