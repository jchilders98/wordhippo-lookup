import Foundation
import WebKit

/// Fetches WordHippo HTML through one hidden WKWebView that shares
/// `WKWebsiteDataStore.default()` with the Turnstile check window.
final class WebKitFetcher: NSObject, WordHippoHTMLFetching, WKNavigationDelegate {
    static let shared = WebKitFetcher()
    let fetchPath = "webkit"

    private var webView: WKWebView?
    private var ready = false
    private var bootstrapping = false
    private var triedHomepage = false
    private var bootstrapWaiters: [(Bool) -> Void] = []
    private var queue: [(URL, (Result<WordHippoHTMLResponse, Error>) -> Void)] = []
    private var busy = false
    private let timeout: TimeInterval = 12

    func prewarm() {
        DispatchQueue.main.async { self.bootstrapIfNeeded() }
    }

    func fetch(url: URL, completion: @escaping (Result<WordHippoHTMLResponse, Error>) -> Void) {
        DispatchQueue.main.async {
            self.queue.append((url, completion))
            self.bootstrapIfNeeded()
            self.pump()
        }
    }

    private func bootstrapIfNeeded() {
        if ready || bootstrapping { return }
        bootstrapping = true
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()
        cfg.defaultWebpagePreferences.allowsContentJavaScript = true
        let wv = WKWebView(frame: NSRect(x: 0, y: 0, width: 1, height: 1), configuration: cfg)
        wv.customUserAgent = ChallengeWindow.safariUserAgent
        wv.navigationDelegate = self
        webView = wv
        loadBootstrap(URL(string: "https://www.wordhippo.com/robots.txt")!)
    }

    private func loadBootstrap(_ url: URL) {
        var req = URLRequest(url: url)
        req.setValue(ChallengeWindow.safariUserAgent, forHTTPHeaderField: "User-Agent")
        webView?.load(req)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard bootstrapping else { return }
        bootstrapping = false
        ready = true
        let waiters = bootstrapWaiters
        bootstrapWaiters.removeAll()
        waiters.forEach { $0(true) }
        pump()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        bootstrapFailed()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        bootstrapFailed()
    }

    private func bootstrapFailed() {
        guard bootstrapping else { return }
        if !triedHomepage {
            triedHomepage = true
            loadBootstrap(URL(string: "https://www.wordhippo.com/")!)
            return
        }
        bootstrapping = false
        ready = false
        let waiters = bootstrapWaiters
        bootstrapWaiters.removeAll()
        waiters.forEach { $0(false) }
        failQueued(LookupError.http(0))
    }

    private func pump() {
        guard ready, !busy, !queue.isEmpty, let webView = webView else { return }
        busy = true
        let item = queue.removeFirst()
        let started = Date()
        var finished = false
        let finish: (Result<WordHippoHTMLResponse, Error>) -> Void = { result in
            guard !finished else { return }
            finished = true
            item.1(result)
            self.busy = false
            self.pump()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) {
            if !finished { finish(.failure(URLError(.timedOut))) }
        }
        let script = """
        const res = await fetch(url, { method: 'GET', credentials: 'include', headers: { 'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8' } });
        const text = await res.text();
        return { status: res.status, text: text };
        """
        webView.callAsyncJavaScript(script, arguments: ["url": item.0.absoluteString], in: nil, in: .page) { result in
            _ = started
            switch result {
            case .failure(let error):
                finish(.failure(error))
            case .success(let value):
                guard let dict = value as? [String: Any],
                      let status = (dict["status"] as? Int) ?? (dict["status"] as? NSNumber)?.intValue,
                      let text = dict["text"] as? String else {
                    finish(.failure(LookupError.http(0)))
                    return
                }
                finish(.success(WordHippoHTMLResponse(statusCode: status, html: text)))
            }
        }
    }

    private func failQueued(_ error: Error) {
        let pending = queue
        queue.removeAll()
        pending.forEach { $0.1(.failure(error)) }
    }
}
