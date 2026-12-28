import Foundation
import WebKit

/// Loads WordHippo pages as top-level `WKWebView` navigations, sharing
/// `WKWebsiteDataStore.default()` with the Turnstile check window.
/// Subresource blocking applies only to this fetcher, never to the check window.
final class WebKitFetcher: NSObject, WordHippoHTMLFetching, WKNavigationDelegate {
    static let shared = WebKitFetcher()
    let fetchPath = "webkit-nav"

    private var webView: WKWebView?
    private var rulesReady = false
    private var compilingRules = false
    private var queue: [(URL, (Result<WordHippoHTMLResponse, Error>) -> Void)] = []
    private var busy = false
    private var generation = 0
    private var mainStatus = 0
    private var activeCompletion: ((Result<WordHippoHTMLResponse, Error>) -> Void)?
    private let timeout: TimeInterval = 12

    func prewarm() {
        DispatchQueue.main.async { self.prepareWebView() }
    }

    func fetch(url: URL, completion: @escaping (Result<WordHippoHTMLResponse, Error>) -> Void) {
        DispatchQueue.main.async {
            self.queue.append((url, completion))
            self.prepareWebView()
            self.pump()
        }
    }

    private func prepareWebView() {
        if webView != nil || compilingRules { return }
        compilingRules = true
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()
        cfg.defaultWebpagePreferences.allowsContentJavaScript = true
        compileRules { [weak self] list in
            guard let self = self else { return }
            if let list = list {
                cfg.userContentController.add(list)
            }
            let wv = WKWebView(frame: NSRect(x: 0, y: 0, width: 1, height: 1), configuration: cfg)
            wv.customUserAgent = ChallengeWindow.safariUserAgent
            wv.navigationDelegate = self
            self.webView = wv
            self.rulesReady = true
            self.compilingRules = false
            self.pump()
        }
    }

    private func compileRules(completion: @escaping (WKContentRuleList?) -> Void) {
        let json = """
        [
          {"trigger":{"url-filter":".*","load-type":["third-party"]},"action":{"type":"block"}},
          {"trigger":{"url-filter":".*","resource-type":["image","media","font","style-sheet"]},"action":{"type":"block"}}
        ]
        """
        guard let store = WKContentRuleListStore.default() else {
            completion(nil)
            return
        }
        store.compileContentRuleList(forIdentifier: "wordhippo-fetch-nav", encodedContentRuleList: json) { list, _ in
            DispatchQueue.main.async { completion(list) }
        }
    }

    private func pump() {
        guard rulesReady, !busy, !queue.isEmpty, let webView = webView else { return }
        busy = true
        generation += 1
        let id = generation
        mainStatus = 0
        let item = queue.removeFirst()
        activeCompletion = item.1
        var req = URLRequest(url: item.0)
        req.setValue(ChallengeWindow.safariUserAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        webView.load(req)
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
            guard let self = self, self.generation == id, self.activeCompletion != nil else { return }
            self.webView?.stopLoading()
            self.finishActive(.failure(URLError(.timedOut)))
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if navigationResponse.isForMainFrame, let http = navigationResponse.response as? HTTPURLResponse {
            mainStatus = http.statusCode
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let id = generation
        webView.evaluateJavaScript("document.documentElement ? document.documentElement.outerHTML : ''") { [weak self] result, _ in
            guard let self = self, self.generation == id else { return }
            let html = (result as? String) ?? ""
            let status = self.mainStatus == 0 ? 200 : self.mainStatus
            self.finishActive(.success(WordHippoHTMLResponse(statusCode: status, html: html)))
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        failNavigation(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        failNavigation(error)
    }

    private func failNavigation(_ error: Error) {
        if mainStatus == 503 {
            let id = generation
            webView?.evaluateJavaScript("document.documentElement ? document.documentElement.outerHTML : ''") { [weak self] result, _ in
                guard let self = self, self.generation == id else { return }
                let html = (result as? String) ?? ""
                self.finishActive(.success(WordHippoHTMLResponse(statusCode: 503, html: html)))
            }
            return
        }
        finishActive(.failure(error))
    }

    private func finishActive(_ result: Result<WordHippoHTMLResponse, Error>) {
        guard let completion = activeCompletion else { return }
        activeCompletion = nil
        completion(result)
        busy = false
        pump()
    }
}
