import Foundation

/// WordHippo lookup pages can answer with a Cloudflare Turnstile interstitial
/// instead of results. Detection only — the user completes the check.
enum WordHippoChallenge {
    static let userMessage = "WordHippo asked for a browser check before showing results."

    static func isChallenge(status: Int, body: String) -> Bool {
        let b = body.lowercased()
        let markers = b.contains("cf-turnstile")
            || b.contains("cf-turnstile-response")
            || b.contains("/what-is/recaptcha.bot")
            || b.contains("challenges.cloudflare.com/turnstile")
        if markers { return true }
        return status == 503 && b.contains("turnstile")
    }

    static func isChallenge(status: Int, data: Data) -> Bool {
        let body = String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .isoLatin1)
            ?? ""
        return isChallenge(status: status, body: body)
    }
}

enum LookupError: Error {
    case http(Int)
    case challenge

    var message: String {
        switch self {
        case .http(let c): return "WordHippo returned HTTP \(c)."
        case .challenge: return WordHippoChallenge.userMessage
        }
    }
}
