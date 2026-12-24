import Foundation
#if canImport(SQLite3)
import SQLite3
#elseif canImport(CSQLite)
import CSQLite
#endif

/// Read-only FTS5 store for Quotes / Lore. Opened lazily on a background
/// queue the first time a reference tab is used — never during app launch
/// or a WordHippo lookup.
final class SQLiteReferenceStore {
    static let shared = SQLiteReferenceStore()

    private let queue = DispatchQueue(label: "wordhippo.reference.sqlite", qos: .userInitiated)
    private var db: OpaquePointer?
    private var openAttempted = false
    private var openError: String?
    private let pathOverride: String?
    private var generation = 0

    init(path: String? = nil) {
        pathOverride = path
    }

    /// Candidate locations: explicit path, app bundle Resources, repo Resources/.
    static func defaultPath() -> String? {
        if let override = ProcessInfo.processInfo.environment["WORDHIPPO_REFERENCE_DB"],
           FileManager.default.fileExists(atPath: override) {
            return override
        }
        #if canImport(Darwin)
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent("reference.sqlite").path,
           FileManager.default.fileExists(atPath: bundled) {
            return bundled
        }
        #endif
        let cwd = FileManager.default.currentDirectoryPath
        for rel in ["Resources/reference.sqlite", "../Resources/reference.sqlite"] {
            let p = (cwd as NSString).appendingPathComponent(rel)
            if FileManager.default.fileExists(atPath: p) { return p }
        }
        return nil
    }

    func cancelPending() {
        queue.async { self.generation += 1 }
    }

    /// Search off the calling thread. `token` is compared against the latest
    /// generation so a stale lookup can drop its result.
    func search(query: String, kind: ReferenceKind, limit: Int = 30, token: Int,
                completion: @escaping (Int, ReferenceSearchResult) -> Void) {
        queue.async {
            let myGen = self.generation
            let result = self.searchSync(query: query, kind: kind, limit: limit)
            if myGen != self.generation {
                return
            }
            DispatchQueue.main.async { completion(token, result) }
        }
    }

    /// Synchronous search for tests. Opens the DB on first use.
    func searchSync(query: String, kind: ReferenceKind, limit: Int = 30) -> ReferenceSearchResult {
        let t0 = Date()
        let match = ReferenceQuery.matchExpression(query)
        if match.isEmpty {
            return ReferenceSearchResult(hits: [], status: .emptyQuery, elapsedMs: 0)
        }
        guard let db = openIfNeeded() else {
            return ReferenceSearchResult(hits: [], status: .missingDatabase, elapsedMs: ms(since: t0))
        }
        let sql = """
        SELECT e.id, e.title, e.author, e.body, e.source,
               CASE
                 WHEN instr(snippet(entries_fts, 2, '<mark>', '</mark>', '…', 28), '<mark>') > 0
                   THEN snippet(entries_fts, 2, '<mark>', '</mark>', '…', 28)
                 ELSE snippet(entries_fts, 0, '<mark>', '</mark>', '…', 16)
               END AS snip,
               bm25(entries_fts, 12.0, 4.0, 1.0) AS rank
        FROM entries_fts
        JOIN entries e ON e.id = entries_fts.rowid
        WHERE entries_fts MATCH ? AND e.kind = ?
        ORDER BY rank
        LIMIT ?
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt = stmt else {
            return ReferenceSearchResult(hits: [], status: .error(Self.errmsg(db)), elapsedMs: ms(since: t0))
        }
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(stmt, 1, match, -1, transient)
        sqlite3_bind_text(stmt, 2, kind.rawValue, -1, transient)
        sqlite3_bind_int(stmt, 3, Int32(limit))

        var hits: [ReferenceHit] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let id = String(sqlite3_column_int64(stmt, 0))
            let title = col(stmt, 1)
            let author = col(stmt, 2)
            let body = col(stmt, 3)
            let source = col(stmt, 4)
            var snip = col(stmt, 5)
            if snip.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                snip = String(body.prefix(220))
            }
            hits.append(ReferenceHit(id: id, title: title, author: author, snippet: snip,
                                     body: body, source: source, sourceURL: nil).cleanedMarkup())
        }
        let elapsed = ms(since: t0)
        if hits.isEmpty {
            return ReferenceSearchResult(hits: [], status: .noHits, elapsedMs: elapsed)
        }
        return ReferenceSearchResult(hits: hits, status: .ok, elapsedMs: elapsed)
    }

    /// Exact hits stay first. When they are sparse, backfill from WordHippo synonyms.
    func searchWithBackfill(query: String, synonyms: [String], kind: ReferenceKind, token: Int,
                            completion: @escaping (Int, ReferenceSearchResult, [ReferenceHit], [String]) -> Void) {
        queue.async {
            let myGen = self.generation
            let exact = self.searchSync(query: query, kind: kind, limit: 30)
            var related: [ReferenceHit] = []
            var matched: [String] = []
            if exact.hits.count < ReferenceBackfill.sparseThreshold {
                let syns = ReferenceBackfill.cleanSynonyms(synonyms, excluding: query)
                var grouped: [(String, [ReferenceHit])] = []
                for syn in syns {
                    let r = self.searchSync(query: syn, kind: kind, limit: 8)
                    grouped.append((syn, r.hits))
                }
                let merged = ReferenceBackfill.merge(exact: exact.hits, relatedBySynonym: grouped)
                related = merged.related
                matched = merged.matched
            }
            if myGen != self.generation { return }
            let relatedOut = related
            let matchedOut = matched
            DispatchQueue.main.async { completion(token, exact, relatedOut, matchedOut) }
        }
    }

    func close() {
        queue.sync {
            if let db = db { sqlite3_close(db) }
            db = nil
            openAttempted = false
        }
    }

    // MARK: Internals

    private func openIfNeeded() -> OpaquePointer? {
        if let db = db { return db }
        if openAttempted { return nil }
        openAttempted = true
        guard let path = pathOverride ?? SQLiteReferenceStore.defaultPath() else {
            openError = "missing"
            return nil
        }
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX
        if sqlite3_open_v2(path, &handle, flags, nil) != SQLITE_OK {
            openError = handle.map { Self.errmsg($0) } ?? "open failed"
            if let handle = handle { sqlite3_close(handle) }
            return nil
        }
        db = handle
        return handle
    }

    private func col(_ stmt: OpaquePointer, _ i: Int32) -> String {
        return Self.utf8CString(sqlite3_column_text(stmt, i))
    }

    /// macOS imports SQLite text pointers as `UnsafePointer<UInt8>`; Linux may use
    /// `UnsafePointer<CChar>`. Rebind through raw memory so Swift 5 accepts both.
    private static func utf8CString<T>(_ raw: UnsafePointer<T>?) -> String {
        guard let raw = raw else { return "" }
        return String(cString: UnsafeRawPointer(raw).assumingMemoryBound(to: CChar.self))
    }

    private static func errmsg(_ db: OpaquePointer) -> String {
        return utf8CString(sqlite3_errmsg(db))
    }

    private func ms(since t0: Date) -> Double {
        return Date().timeIntervalSince(t0) * 1000
    }
}

/// Build a tiny on-disk FTS5 database with the production schema (tests).
enum ReferenceSchema {
    static let createSQL = """
    CREATE TABLE entries (
      id INTEGER PRIMARY KEY,
      kind TEXT NOT NULL,
      title TEXT NOT NULL,
      author TEXT NOT NULL DEFAULT '',
      body TEXT NOT NULL,
      source TEXT NOT NULL,
      source_id TEXT NOT NULL DEFAULT ''
    );
    CREATE VIRTUAL TABLE entries_fts USING fts5(
      title, author, body,
      content='entries', content_rowid='id',
      tokenize='unicode61 remove_diacritics 2',
      prefix='2 3',
      detail=column
    );
    """

    @discardableResult
    static func writeSample(to path: String) -> Bool {
        try? FileManager.default.removeItem(atPath: path)
        var db: OpaquePointer?
        guard sqlite3_open(path, &db) == SQLITE_OK, let db = db else { return false }
        defer { sqlite3_close(db) }
        guard sqlite3_exec(db, createSQL, nil, nil, nil) == SQLITE_OK else { return false }
        let rows: [(String, String, String, String, String)] = [
            ("quote", "Happy man, happy dole.", "THOMAS A KEMPIS",
             "Happy man, happy dole.", "Bartlett's Familiar Quotations (9th ed.)"),
            ("quote", "We few, we happy few, we band of brothers.", "WILLIAM SHAKESPEARE",
             "We few, we happy few, we band of brothers.", "Bartlett's Familiar Quotations (9th ed.)"),
            ("quote", "I am dying, Egypt, dying.", "WILLIAM SHAKESPEARE",
             "I am dying, Egypt, dying.", "Bartlett's Familiar Quotations (9th ed.)"),
            ("quote", "A seedy coat", "ANON",
             "He wore a seedy coat and smiled.", "Bartlett's Familiar Quotations (9th ed.)"),
            ("lore", "Labyrinth", "E. Cobham Brewer",
             "A mass of buildings or garden-walks, so complicated as to puzzle strangers.",
             "Brewer's Dictionary of Phrase and Fable (1895, vol. 2)"),
            ("lore", "Laconic", "E. Cobham Brewer",
             "Very concise and pithy. A Spartan was called a Lacon.",
             "Brewer's Dictionary of Phrase and Fable (1895, vol. 2)"),
            ("lore", "Prometheus And Pandora", "Thomas Bulfinch",
             "Before earth and sea and heaven were created, all things wore one aspect, Chaos.",
             "Bulfinch's Mythology — Stories Of Gods And Heroes"),
            ("lore", "The Fox And The Grapes", "Aesop",
             "A hungry Fox saw some fine bunches of Grapes hanging from a vine.",
             "Aesop's Fables (V. S. Vernon Jones translation)"),
        ]
        let insert = "INSERT INTO entries(kind, title, author, body, source) VALUES (?,?,?,?,?)"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, insert, -1, &stmt, nil) == SQLITE_OK, let stmt = stmt else { return false }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for r in rows {
            sqlite3_reset(stmt)
            sqlite3_bind_text(stmt, 1, r.0, -1, transient)
            sqlite3_bind_text(stmt, 2, r.1, -1, transient)
            sqlite3_bind_text(stmt, 3, r.2, -1, transient)
            sqlite3_bind_text(stmt, 4, r.3, -1, transient)
            sqlite3_bind_text(stmt, 5, r.4, -1, transient)
            if sqlite3_step(stmt) != SQLITE_DONE { sqlite3_finalize(stmt); return false }
        }
        sqlite3_finalize(stmt)
        return sqlite3_exec(db, "INSERT INTO entries_fts(entries_fts) VALUES('rebuild')", nil, nil, nil) == SQLITE_OK
    }
}
