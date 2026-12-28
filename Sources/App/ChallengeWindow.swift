import Cocoa
import WebKit

/// Check window that can take focus. The lookup panel is floating and never key,
/// so this window sits above `.floating` and joins the active Space.
private final class CheckPanel: NSPanel {
    override var canBecomeKey: Bool { return true }
    override var canBecomeMain: Bool { return true }
}

/// Lets the user complete WordHippo's Turnstile check. Does not read, solve,
/// or submit the challenge token itself — the page's own form does that.
final class ChallengeWindow: NSObject, WKNavigationDelegate, NSWindowDelegate {
    static let shared = ChallengeWindow()
    static let safariUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"

    private var window: NSPanel?
    private var webView: WKWebView?
    private var onDone: ((Bool) -> Void)?
    private var finished = false
    private var sawVerifySubmit = false

    var isVisible: Bool { window?.isVisible == true }

    func present(url: URL, onDone: @escaping (Bool) -> Void) {
        if isVisible {
            raise()
            return
        }
        close(success: false, notify: false)
        self.onDone = onDone
        finished = false
        sawVerifySubmit = false

        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()
        cfg.defaultWebpagePreferences.allowsContentJavaScript = true
        let wv = WKWebView(frame: NSRect(x: 0, y: 0, width: 460, height: 560), configuration: cfg)
        wv.customUserAgent = ChallengeWindow.safariUserAgent
        wv.navigationDelegate = self
        webView = wv

        let win = CheckPanel(contentRect: NSRect(x: 0, y: 0, width: 460, height: 620),
                             styleMask: [.titled, .closable],
                             backing: .buffered, defer: false)
        win.title = "WordHippo check"
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.level = .statusBar
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .moveToActiveSpace]
        win.hidesOnDeactivate = false
        win.isFloatingPanel = true
        win.becomesKeyOnlyIfNeeded = false

        let root = NSView(frame: NSRect(x: 0, y: 0, width: 460, height: 620))
        root.autoresizingMask = [.width, .height]
        let note = NSTextField(wrappingLabelWithString: "WordHippo needs a browser check. Click the checkbox below. This window closes when the check finishes.")
        note.frame = NSRect(x: 14, y: 572, width: 432, height: 36)
        note.font = .systemFont(ofSize: 12)
        wv.frame = NSRect(x: 0, y: 0, width: 460, height: 564)
        wv.autoresizingMask = [.width, .height]
        root.addSubview(wv)
        root.addSubview(note)
        win.contentView = root
        win.center()
        window = win

        copySharedCookiesIntoWebView {
            var req = URLRequest(url: url)
            req.setValue(ChallengeWindow.safariUserAgent, forHTTPHeaderField: "User-Agent")
            wv.load(req)
            self.raise()
        }
    }

    func windowWillClose(_ notification: Notification) {
        close(success: false, notify: true)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if WordHippoChallenge.isVerifyURL(navigationAction.request.url) {
            sawVerifySubmit = true
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if WordHippoChallenge.isVerifyURL(webView.url) { return }
        webView.evaluateJavaScript("document.documentElement.outerHTML") { [weak self] result, _ in
            guard let self = self, let html = result as? String else { return }
            if WordHippoChallenge.isCompletedCheck(url: webView.url, html: html, sawVerifySubmit: self.sawVerifySubmit) {
                self.syncCookiesThenFinish(success: true)
            }
        }
    }

    private func raise() {
        guard let win = window else { return }
        win.level = .statusBar
        NSApp.activate(ignoringOtherApps: true)
        win.orderFrontRegardless()
        win.makeKeyAndOrderFront(nil)
    }

    private func copySharedCookiesIntoWebView(then: @escaping () -> Void) {
        let store = WKWebsiteDataStore.default().httpCookieStore
        let cookies = HTTPCookieStorage.shared.cookies ?? []
        let group = DispatchGroup()
        for c in cookies where c.domain.contains("wordhippo") {
            group.enter()
            store.setCookie(c) { group.leave() }
        }
        group.notify(queue: .main, execute: then)
    }

    private func syncCookiesThenFinish(success: Bool) {
        WKWebsiteDataStore.default().httpCookieStore.getAllCookies { [weak self] cookies in
            for c in cookies where c.domain.contains("wordhippo") {
                HTTPCookieStorage.shared.setCookie(c)
            }
            DispatchQueue.main.async { self?.close(success: success, notify: true) }
        }
    }

    private func close(success: Bool, notify: Bool) {
        guard !finished else { return }
        finished = true
        let cb = onDone
        onDone = nil
        window?.orderOut(nil)
        window = nil
        webView = nil
        if notify { cb?(success) }
    }
}
