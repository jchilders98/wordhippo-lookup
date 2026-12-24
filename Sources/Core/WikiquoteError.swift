import Foundation

/// Failure type for Wikiquote fetches. `Result` requires `Failure: Error`;
/// a bare `String` does not compile under Swift 5 / macOS `swiftc`.
enum WikiquoteError: Error, LocalizedError, Equatable {
    case offline
    case timeout
    case http(Int)
    case noPage
    case noQuotes
    case network(String)

    var message: String {
        switch self {
        case .offline: return "You appear to be offline."
        case .timeout: return "Wikiquote timed out."
        case .http(let code): return "Wikiquote returned HTTP \(code)."
        case .noPage: return "No Wikiquote page for this word."
        case .noQuotes: return "No Wikiquote quotes for this word."
        case .network(let s): return s
        }
    }

    var errorDescription: String? { message }

    static func from(urlError: URLError) -> WikiquoteError {
        switch urlError.code {
        case .timedOut: return .timeout
        case .notConnectedToInternet, .networkConnectionLost: return .offline
        default: return .network("Couldn’t reach Wikiquote.")
        }
    }

    static func from(message: String) -> WikiquoteError {
        switch message {
        case "You appear to be offline.": return .offline
        case "Wikiquote timed out.": return .timeout
        case "No Wikiquote page for this word.": return .noPage
        case "No Wikiquote quotes for this word.": return .noQuotes
        default: return .network(message)
        }
    }
}
