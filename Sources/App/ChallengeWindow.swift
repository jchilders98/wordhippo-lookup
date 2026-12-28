import Cocoa
import WebKit

/// Lets the user complete WordHippo's Turnstile check. Does not read, solve,
/// or submit the challenge token itself — the page's own form does that.
final class ChallengeWindow: NSObject, WKNavigationDelegate, NSWindowDelegate {
    static let shared = ChallengeWindow()

    private var window: NSWindow?
    private var webView: WKWebView?
    private var onDone: ((Bool) -> Void)?
    private var finished = false

    func present(url: URL, onDone: @escaping (Bool) -> Void) {
        close(success: false, notify: false)
        self.onDone = onDone
        finished = false

        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()
        let wv = WKWebView(frame: NSRect(x: 0, y: 0, width: 420, height: 520), configuration: cfg)
        wv.navigationDelegate = self
        webView = wv

        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 560),
                           styleMask: [.titled, .closable],
                           backing: .buffered, defer: false)
        win.title = "WordHippo check"
        win.isReleasedWhenClosed = false
        win.delegate = self
        let root = NSView(frame: win.contentView?.bounds ?? .zero)
        root.autoresizingMask = [.width, .height]
        let note = NSTextField(wrappingLabelWithString: "WordHippo asked for a browser check. Complete it here, then this window closes and the lookup retries.")
        note.frame = NSRect(x: 12, y: 524, width: 396, height: 28)
        note.font = .systemFont(ofSize: 11)
        wv.frame = NSRect(x: 0, y: 0, width: 420, height: 520)
        wv.autoresizingMask = [.width, .height]
        root.addSubview(wv)
        root.addSubview(note)
        win.contentView = root
        win.center()
        window = win

        copySharedCookiesIntoWebView {
            wv.load(URLRequest(url: url))
            win.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    func windowWillClose(_ notification: Notification) {
        close(success: false, notify: true)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        webView.evaluateJavaScript("document.documentElement.outerHTML") { [weak self] result, _ in
            guard let self = self, let html = result as? String else { return }
            if WordHippoChallenge.isChallenge(status: 200, body: html) { return }
            if html.contains("titleHeader") {
                self.syncCookiesThenFinish(success: true)
            }
        }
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
