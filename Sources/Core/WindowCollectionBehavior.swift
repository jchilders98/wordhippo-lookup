import Foundation

/// AppKit rejects some `NSWindow.CollectionBehavior` combinations at runtime.
/// These checks use the flag names so the Linux test suite can audit source assignments.
enum WindowCollectionBehavior {
    /// Pairs AppKit treats as mutually exclusive.
    static let exclusivePairs: [(String, String)] = [
        ("canJoinAllSpaces", "moveToActiveSpace"),
        ("managed", "transient"),
        ("fullScreenPrimary", "fullScreenAuxiliary"),
        ("fullScreenPrimary", "fullScreenNone"),
        ("fullScreenAuxiliary", "fullScreenNone"),
    ]

    static func conflicts(in flags: [String]) -> [String] {
        let set = Set(flags)
        return exclusivePairs.compactMap { a, b in
            set.contains(a) && set.contains(b) ? "\(a) + \(b)" : nil
        }
    }

    /// Flag names inside a `collectionBehavior = [...]` assignment.
    static func flags(inAssignment line: String) -> [String] {
        guard let open = line.firstIndex(of: "["), let close = line.lastIndex(of: "]"), open < close else { return [] }
        let inner = line[line.index(after: open)..<close]
        return inner.split(separator: ",").compactMap { part in
            let t = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard t.hasPrefix(".") else { return nil }
            return String(t.dropFirst())
        }
    }
}
