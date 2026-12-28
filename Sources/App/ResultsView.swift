import Cocoa
import WebKit

protocol ResultsViewDelegate: AnyObject {
    func resultsView(_ view: ResultsView, didSelectTab tab: LookupTab)
    func resultsView(_ view: ResultsView, lookup word: String)
    func resultsView(_ view: ResultsView, showMenuForText text: String, lookup: String, at point: CGPoint)
    func resultsView(_ view: ResultsView, menuAction action: String, arg: String)
    func resultsView(_ view: ResultsView, replaceWith text: String)
    func resultsViewDidRequestRetry(_ view: ResultsView)
    func resultsViewDidRequestChallenge(_ view: ResultsView)
    func resultsView(_ view: ResultsView, navigateHistory direction: Int)  // -1 back, +1 forward
    func resultsViewDidRequestOpenAccessSettings(_ view: ResultsView)
    func resultsViewDidSelectWho(_ view: ResultsView)
    func resultsView(_ view: ResultsView, whoLookup name: String)
    func resultsView(_ view: ResultsView, whoPick wikiTitle: String)
    func resultsView(_ view: ResultsView, didSelectReference tab: ReferenceTab)
    func resultsView(_ view: ResultsView, copyReference text: String)
    func resultsView(_ view: ResultsView, showReferenceMenu copy: String, lookup: String, at point: CGPoint)
}

/// WKWebView that accepts the very first click (the panel never becomes key, so every click is a "first" click)
/// and suppresses WebKit's own context menu. Also intercepts history navigation gestures that WebKit would swallow.
final class ClickThroughWebView: WKWebView {
    var historyHandler: ((Int) -> Void)?
    /// Word under the pointer, kept current by the page's mouseover messages (lets right-click act synchronously).
    var hoveredWord: (text: String, lookup: String)?
    var contextHandler: ((String, String, CGPoint) -> Void)?
    var referenceContextHandler: ((String, String, CGPoint) -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { return true }
    override var mouseDownCanMoveWindow: Bool { return false }
    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) { menu.removeAllItems() }
    override func menu(for event: NSEvent) -> NSMenu? { return nil }

    // Native right-click. WebKit's DOM "contextmenu" event is not reliable in a non-activating panel,
    // so we handle the click ourselves and present the menu with the real NSEvent.
    override func rightMouseDown(with event: NSEvent) { handleContext(event) }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { handleContext(event); return }   // ⌃-click
        super.mouseDown(with: event)
    }

    private func handleContext(_ event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let y = isFlipped ? p.y : bounds.height - p.y
        // Always hit-test the page at the click point. The cached `hoveredWord` comes from DOM mouseover
        // messages, which are NOT re-sent when the list scrolls, streams in more chips, expands "more ❯",
        // or swaps results under a stationary pointer — so it could name a neighbouring word (the
        // "replaced the wrong word" bug). It is only logged now, never used to pick the word.
        let hovered = hoveredWord?.text
        evaluateJavaScript("WH.hit(\(p.x),\(y))") { [weak self] result, error in
            guard let self = self else { return }
            if let arr = result as? [String], arr.count >= 2 {
                DebugLog.log("rightMouseDown at (\(Int(p.x)),\(Int(y))) hit=\(arr[0]) hovered=\(hovered ?? "nil")\(hovered != nil && hovered != arr[0] ? " (stale hover ignored)" : "")")
                if arr.count >= 3 && arr[2] == "ref" {
                    self.referenceContextHandler?(arr[0], arr[1], CGPoint(x: p.x, y: y))
                } else {
                    self.contextHandler?(arr[0], arr[1], CGPoint(x: p.x, y: y))
                }
            } else {
                DebugLog.log("rightMouseDown at (\(Int(p.x)),\(Int(y))): no word under pointer (\(error?.localizedDescription ?? "ok")) hovered=\(hovered ?? "nil")")
            }
        }
    }

    // Three-finger swipe (System Settings ▸ Trackpad ▸ “Swipe between pages”).
    // Positive deltaX = fingers moved right = back, matching Safari.
    override func swipe(with event: NSEvent) {
        if event.deltaX > 0.5 { historyHandler?(-1); return }
        if event.deltaX < -0.5 { historyHandler?(1); return }
        super.swipe(with: event)
    }

    // Two-finger trackpad swipe, when “Swipe between pages” is set to two fingers.
    // Vertical scrolling is passed through to WebKit unchanged.
    private var gestureDx: CGFloat = 0
    private var gestureDy: CGFloat = 0
    private var trackingSwipe = false

    override func scrollWheel(with event: NSEvent) {
        if trackingSwipe { return }

        if event.phase == .began {
            gestureDx = 0
            gestureDy = 0
        }
        if event.phase == .began || event.phase == .changed {
            gestureDx += event.scrollingDeltaX
            gestureDy += event.scrollingDeltaY
            if NSEvent.isSwipeTrackingFromScrollEventsEnabled,
               event.hasPreciseScrollingDeltas,
               abs(gestureDx) > 8,
               abs(gestureDx) > abs(gestureDy) * 1.4 {
                trackingSwipe = true
                let goBack = gestureDx > 0
                event.trackSwipeEvent(options: [.lockDirection, .clampGestureAmount],
                                      dampenAmountThresholdMin: goBack ? 0 : -1,
                                      max: goBack ? 1 : 0) { [weak self] amount, phase, complete, _ in
                    if complete {
                        let fired = (goBack && amount >= 1) || (!goBack && amount <= -1)
                        if fired { self?.historyHandler?(goBack ? -1 : 1) }
                        DispatchQueue.main.async {
                            self?.trackingSwipe = false
                            self?.gestureDx = 0
                            self?.gestureDy = 0
                        }
                    }
                }
                return
            }
        }
        if event.phase == .ended || event.phase == .cancelled {
            gestureDx = 0
            gestureDy = 0
        }
        super.scrollWheel(with: event)
    }

    // Mouse back / forward buttons (typically 3 and 4).
    override func otherMouseDown(with event: NSEvent) {
        switch event.buttonNumber {
        case 3: historyHandler?(-1)
        case 4: historyHandler?(1)
        default: super.otherMouseDown(with: event)
        }
    }
}

/// Avoids the WKUserContentController -> handler retain cycle.
private final class ScriptProxy: NSObject, WKScriptMessageHandler {
    weak var target: ResultsView?
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.handle(message)
    }
}

/// Hosts the local results page and is the single entry point for pushing results into it.
/// Results are appended in ~16 ms batches so a fast stream doesn't cause one JS call per word.
final class ResultsView: NSObject, WKNavigationDelegate {
    let webView: ClickThroughWebView
    weak var delegate: ResultsViewDelegate?

    private var isReady = false
    private var pendingJS: [String] = []
    private var queue: [ResultEvent] = []
    private var flushScheduled = false
    private var lastNav: TimeInterval = 0

    override init() {
        let cfg = WKWebViewConfiguration()
        let proxy = ScriptProxy()
        cfg.userContentController.add(proxy, name: "wh")
        webView = ClickThroughWebView(frame: .zero, configuration: cfg)
        super.init()
        proxy.target = self
        webView.navigationDelegate = self
        webView.historyHandler = { [weak self] dir in self?.navigate(dir) }
        webView.contextHandler = { [weak self] text, lookup, point in
            guard let self = self else { return }
            self.delegate?.resultsView(self, showMenuForText: text, lookup: lookup, at: point)
        }
        webView.referenceContextHandler = { [weak self] copy, lookup, point in
            guard let self = self else { return }
            self.delegate?.resultsView(self, showReferenceMenu: copy, lookup: lookup, at: point)
        }
        // Transparent background so the panel's vibrancy shows through. Guarded: it is a private KVC key.
        if webView.responds(to: NSSelectorFromString("_setDrawsBackground:")) {
            webView.setValue(false, forKey: "drawsBackground")
        }
        if #available(macOS 12.0, *) { webView.underPageBackgroundColor = .clear }
        webView.loadHTMLString(ResultsHTML.page, baseURL: nil)
    }

    // MARK: Public API (main thread)

    /// New lookup: drops anything still queued from the previous one and shows the loading skeleton.
    /// `slide` is -1 (coming from back), +1 (coming from forward), or 0 (no animation).
    func reset(tab: LookupTab, slide: Int = 0) {
        queue.removeAll()
        run("WH.reset(\(Self.js(tab.rawValue)),\(slide))")
    }

    /// Streaming append (coalesced to ~16 ms).
    func append(_ events: [ResultEvent]) {
        guard !events.isEmpty else { return }
        queue.append(contentsOf: events)
        guard !flushScheduled else { return }
        flushScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.016) { [weak self] in
            self?.flushScheduled = false
            self?.flushQueue()
        }
    }

    /// Stream finished.
    func finish() {
        flushQueue()
        run("WH.done()")
    }

    /// Render a whole result set at once (cache hit, or silent refresh that differs from what is on screen).
    func replaceAll(_ events: [ResultEvent]) {
        queue.removeAll()
        run("WH.replaceAll(\(ResultEvent.jsonString(events)))")
    }

    func fail(_ message: String) {
        flushQueue()
        run("WH.fail(\(Self.js(message)))")
    }

    /// In-page context menu (a native NSMenu is dismissed instantly when shown from a non-activating panel).
    func showMenu(at point: CGPoint, items: [[String: Any]]) {
        guard let data = try? JSONSerialization.data(withJSONObject: items),
              let json = String(data: data, encoding: .utf8) else { return }
        run("WH.showMenu(\(Int(point.x)),\(Int(point.y)),\(json))")
    }

    /// Debug: chip centre in page coordinates, or nil.
    func firstChip(_ completion: @escaping ([Any]?) -> Void) {
        webView.evaluateJavaScript("WH.firstChip()") { r, _ in completion(r as? [Any]) }
    }

    // MARK: Who is this?

    func setWhoAvailable(_ on: Bool) { run("WH.setWho(\(on ? "true" : "false"))") }

    func setEtymologyAvailable(_ on: Bool) { run("WH.setEtymology(\(on ? "true" : "false"))") }

    func whoReset(layout: [[String: String]], slide: Int) {
        queue.removeAll()
        run("WH.whoReset(\(Self.json(layout)),\(slide))")
    }

    func whoLayout(_ layout: [[String: String]]) { run("WH.whoLayout(\(Self.json(layout)))") }

    func whoSection(_ section: [String: Any]) { run("WH.whoSection(\(Self.json(section)))") }

    func refReset(tab: ReferenceTab, slide: Int) {
        queue.removeAll()
        run("WH.refReset(\(Self.js(tab.rawValue)),\(slide))")
    }

    func refShow(_ payload: [String: Any]) {
        run("WH.refShow(\(Self.json(payload)))")
    }

    func etymShow(_ payload: [String: Any]) {
        run("WH.etymShow(\(Self.json(payload)))")
    }

    func refAppendRelated(_ payload: [String: Any]) {
        run("WH.refAppendRelated(\(Self.json(payload)))")
    }

    static func json(_ obj: Any) -> String {
        guard JSONSerialization.isValidJSONObject(obj),
              let d = try? JSONSerialization.data(withJSONObject: obj), let s = String(data: d, encoding: .utf8) else { return "null" }
        return s
    }

    func toast(_ message: String) { run("WH.toast(\(Self.js(message)))") }
    func setHint(_ text: String) { run("WH.setHint(\(Self.js(text)))") }

    func setAccessGranted(_ granted: Bool) {
        run("WH.setAccess(\(granted ? "true" : "false"),\(Self.js(AccessSettings.pathDescription)))")
    }

    func setGate(_ on: Bool) { run("WH.setGate(\(on ? "true" : "false"))") }
    func setSource(_ text: String) { run("WH.setSource(\(Self.js(text)))") }

    // MARK: Internals

    private func navigate(_ direction: Int) {
        let now = Date().timeIntervalSince1970
        if now - lastNav < 0.4 { return }
        lastNav = now
        delegate?.resultsView(self, navigateHistory: direction)
    }

    private func flushQueue() {
        guard !queue.isEmpty else { return }
        let batch = queue
        queue.removeAll()
        run("WH.apply(\(ResultEvent.jsonString(batch)))")
    }

    private func run(_ js: String) {
        if isReady {
            webView.evaluateJavaScript(js, completionHandler: nil)
        } else {
            pendingJS.append(js)
        }
    }

    static func js(_ s: String) -> String {
        if let data = try? JSONSerialization.data(withJSONObject: s, options: [.fragmentsAllowed]),
           let out = String(data: data, encoding: .utf8) {
            return out
        }
        return "\"\""
    }

    fileprivate func handle(_ message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        switch type {
        case "ready":
            isReady = true
            let js = pendingJS
            pendingJS.removeAll()
            for s in js { webView.evaluateJavaScript(s, completionHandler: nil) }
        case "tab":
            if (body["tab"] as? String) == "who" {
                delegate?.resultsViewDidSelectWho(self)
            } else if let raw = body["tab"] as? String, let tab = LookupTab(rawValue: raw) {
                delegate?.resultsView(self, didSelectTab: tab)
            } else if let raw = body["tab"] as? String, let tab = ReferenceTab(rawValue: raw) {
                delegate?.resultsView(self, didSelectReference: tab)
            }
        case "lookup":
            if let w = body["word"] as? String { delegate?.resultsView(self, lookup: w) }
        case "hover":
            if let t = body["text"] as? String {
                webView.hoveredWord = (t, (body["lookup"] as? String) ?? t)
            } else {
                webView.hoveredWord = nil
            }
        case "menuAction":
            if let a = body["action"] as? String, let g = body["arg"] as? String {
                DebugLog.log("menu action \(a) arg=\(g)")
                delegate?.resultsView(self, menuAction: a, arg: g)
            }
        case "replace":
            if let t = body["text"] as? String {
                DebugLog.log("option-click replace word=\(t)")
                delegate?.resultsView(self, replaceWith: t)
            }
        case "retry":
            delegate?.resultsViewDidRequestRetry(self)
        case "challenge":
            delegate?.resultsViewDidRequestChallenge(self)
        case "nav":
            if let d = body["dir"] as? Int { navigate(d) }
            else if let d = body["dir"] as? Double { navigate(Int(d)) }
        case "openURL":
            if let u = body["url"] as? String, let url = URL(string: u), ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
                DebugLog.log("open source \(url.host ?? "")")
                NSWorkspace.shared.open(url)
            }
        case "whoLookup":
            if let n = body["name"] as? String { delegate?.resultsView(self, whoLookup: n) }
        case "whoPick":
            if let w = body["wiki"] as? String { delegate?.resultsView(self, whoPick: w) }
        case "copyRef":
            if let t = body["text"] as? String { delegate?.resultsView(self, copyReference: t) }
        case "access":
            delegate?.resultsViewDidRequestOpenAccessSettings(self)
        default:
            break
        }
    }

    // MARK: WKNavigationDelegate — never navigate away from the local page.

    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        decisionHandler(navigationAction.navigationType == .other ? .allow : .cancel)
    }
}
