import Foundation

/// WordHippo lookup pages can answer with a Cloudflare Turnstile interstitial
/// instead of results. Detection only — the user completes the check.
enum WordHippoChallenge {
    static let userMessage = "WordHippo asked for a browser check before showing results."
    static let verifyPath = "/what-is/recaptcha.bot"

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

    static func isVerifyURL(_ url: URL?) -> Bool {
        guard let path = url?.path.lowercased() else { return false }
        return path.contains("recaptcha.bot")
    }

    /// The check page's own form posts to `/what-is/recaptcha.bot`, then WordHippo
    /// redirects. Success is that redirect landing on a page that is no longer the challenge.
    static func isCompletedCheck(url: URL?, html: String, sawVerifySubmit: Bool) -> Bool {
        if isChallenge(status: 200, body: html) { return false }
        if isVerifyURL(url) { return false }
        if html.contains("titleHeader") { return true }
        if sawVerifySubmit, let path = url?.path, path.contains("/what-is/") { return true }
        return false
    }
}

/// Auto-open the check window once per launch. Later lookups keep the gate-bar link.
enum ChallengePrompt {
    static func shouldAutoOpen(alreadyOpenedThisSession: Bool, windowVisible: Bool) -> Bool {
        return !alreadyOpenedThisSession && !windowVisible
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
