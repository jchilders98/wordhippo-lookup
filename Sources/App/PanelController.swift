import Cocoa

/// Owns the floating panel and the lookup flow:
///   present(selection) -> show panel + title immediately -> (cache hit? render instantly)
///   -> stream wordhippo page, append words as parsed -> (cache hit? swap in silently if changed).
final class PanelController: NSObject, NSWindowDelegate, ResultsViewDelegate {
    private static let headerHeight: CGFloat = 34

    private let panel = FloatingPanel(contentRect: NSRect(x: 0, y: 0, width: 380, height: 520),
                                      styleMask: [.borderless, .nonactivatingPanel],
                                      backing: .buffered,
                                      defer: false)
    private let root = NSVisualEffectView()
    private let header = DragView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let closeButton = UI.iconButton(symbol: "xmark.circle.fill", fallback: "×", tint: .systemRed, tip: "Close")
    private let miniButton = UI.iconButton(symbol: "minus.circle.fill", fallback: "–", tint: .systemYellow, tip: "Collapse to mini-frame")
    private let backButton = UI.iconButton(symbol: "chevron.left.circle.fill", fallback: "‹", tint: .secondaryLabelColor, tip: "Back")
    private let pill = MiniPill(frame: NSRect(x: 0, y: 0, width: 160, height: 30))
    private let grip = GripView(frame: NSRect(x: 0, y: 0, width: 16, height: 16))
    private let results = ResultsView()

    private let client = WordHippoClient()
    private let cache: ResultCache
    private let replacer = Replacer()

    private struct WhoRef: Equatable {
        var name: String
        var kind: NameKind
        var wiki: String?
    }
    private struct HistoryEntry {
        var word: String
        var tab: LookupTab
        var who: WhoRef? = nil
    }
    private var who: WhoRef?                  // non-nil while the panel shows "Who is this?"
    private var whoJob: WhoLookup?
    private var nameGuess: NameGuess?         // the selection looked like a name → Who? tab available

    private var currentWord = ""
    private var currentTab: LookupTab = Settings.lastTab
    private var backStack: [HistoryEntry] = []
    private var forwardStack: [HistoryEntry] = []
    private var job: LookupJob?
    private var token = 0
    private let forwardButton = UI.iconButton(symbol: "chevron.right.circle.fill", fallback: "›", tint: .secondaryLabelColor, tip: "Forward")

    private var selectionText = ""            // what is selected in the target app right now
    private(set) var target: NSRunningApplication?
    private var isMini = false
    private var expandedFrame = NSRect.zero
    private var positioned = false

    var isVisible: Bool { return panel.isVisible }

    override init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        cache = ResultCache(directory: caches?.appendingPathComponent("com.jeffchilders.wordhippolookup"))
        super.init()
        buildUI()
    }

    // MARK: Setup

    private func buildUI() {
        let size = Settings.panelFrame?.size ?? NSSize(width: 380, height: 520)
        panel.setContentSize(size)
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = false
        panel.minSize = NSSize(width: 300, height: 300)
        panel.delegate = self

        root.material = .popover
        root.blendingMode = .behindWindow
        root.state = .active
        root.wantsLayer = true
        root.layer?.cornerRadius = 12
        root.layer?.masksToBounds = true
        root.layer?.borderWidth = 0.5
        root.layer?.borderColor = NSColor.separatorColor.cgColor
        panel.contentView = root
        root.addTrackingArea(NSTrackingArea(rect: .zero,
                                            options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect],
                                            owner: self, userInfo: nil))

        let w = size.width, h = size.height
        let hh = PanelController.headerHeight

        // Results
        results.delegate = self
        let web = results.webView
        web.frame = NSRect(x: 0, y: 0, width: w, height: h - hh)
        web.autoresizingMask = [.width, .height]
        root.addSubview(web)

        // Header
        header.frame = NSRect(x: 0, y: h - hh, width: w, height: hh)
        header.autoresizingMask = [.width, .minYMargin]
        header.onDoubleClick = { [weak self] in self?.collapse() }
        root.addSubview(header)

        closeButton.frame = NSRect(x: 11, y: (hh - 16) / 2, width: 16, height: 16)
        closeButton.target = self
        closeButton.action = #selector(closePanel)
        header.addSubview(closeButton)

        miniButton.frame = NSRect(x: 32, y: (hh - 16) / 2, width: 16, height: 16)
        miniButton.target = self
        miniButton.action = #selector(collapse)
        header.addSubview(miniButton)

        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.alignment = .center
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.frame = NSRect(x: 60, y: (hh - 17) / 2, width: w - 120, height: 17)
        titleLabel.autoresizingMask = [.width]
        header.addSubview(titleLabel)

        titleLabel.frame = NSRect(x: 60, y: (hh - 17) / 2, width: w - 132, height: 17)

        backButton.frame = NSRect(x: w - 48, y: (hh - 16) / 2, width: 16, height: 16)
        backButton.autoresizingMask = [.minXMargin]
        backButton.target = self
        backButton.action = #selector(goBack)
        backButton.isHidden = true
        backButton.toolTip = "Back (swipe right, or mouse back button)"
        header.addSubview(backButton)

        forwardButton.frame = NSRect(x: w - 28, y: (hh - 16) / 2, width: 16, height: 16)
        forwardButton.autoresizingMask = [.minXMargin]
        forwardButton.target = self
        forwardButton.action = #selector(goForward)
        forwardButton.isHidden = true
        forwardButton.toolTip = "Forward (swipe left, or mouse forward button)"
        header.addSubview(forwardButton)

        panel.onCommandBracket = { [weak self] dir in self?.navigateHistory(dir) }

        // Resize grip
        grip.frame = NSRect(x: w - 16, y: 0, width: 16, height: 16)
        grip.autoresizingMask = [.minXMargin, .maxYMargin]
        root.addSubview(grip)

        // Mini pill (hidden until collapsed)
        pill.frame = root.bounds
        pill.autoresizingMask = [.width, .height]
        pill.isHidden = true
        pill.onClick = { [weak self] in self?.expand() }
        pill.closeButton.target = self
        pill.closeButton.action = #selector(closePanel)
        root.addSubview(pill)
    }

    /// Opens the HTTP connection ahead of time (WKWebView is already loading its local page).
    func prewarm() { client.prewarm(); WhoHTTP.shared.prewarm() }

    func clearCache() { cache.clear(); WhoHTTP.shared.clear() }

    // MARK: Presenting

    func present(selection raw: String, target: NSRunningApplication?) {
        let word = WordUtil.normalize(raw)
        guard !word.isEmpty else { NSSound.beep(); return }
        self.target = target
        selectionText = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        backStack = []
        forwardStack = []
        currentWord = ""
        who = nil
        showPanel()
        refreshAccessBanner()
        // Remember where the word sits in the target app, so Replace can verify / restore it later.
        DispatchQueue.main.async { [weak self] in self?.replacer.rememberSelection(in: target) }
        nameGuess = Settings.detectNames ? NameDetector.detect(raw) : nil
        results.setWhoAvailable(nameGuess != nil)
        if let g = nameGuess {
            DebugLog.log("name detected \"\(g.name)\" kind=\(g.kind.rawValue)")
            whoLookup(WhoRef(name: g.name, kind: g.kind, wiki: nil), pushCurrent: false, slide: 0)
        } else {
            setReplaceHint()
            lookup(word: word, tab: currentTab, pushCurrent: false, slide: 0)
            // On-device tagger missed it (e.g. "Plato"). Start WordHippo immediately so ordinary
            // lookups are not delayed, and confirm against Wikidata in parallel. Only switch to
            // Who? if the top tight match is a person or an organization — not a place or a word sense.
            if Settings.detectNames, NameDetector.isEntityCheckCandidate(raw) {
                let pending = NameDetector.clean(raw)
                let myToken = token
                DebugLog.log("entity check starting \"\(pending)\"")
                EntityCheck.confirm(name: pending) { [weak self] guess in
                    guard let self = self, self.token == myToken, self.who == nil else { return }
                    if let g = guess {
                        DebugLog.log("entity check confirmed \"\(g.name)\" kind=\(g.kind.rawValue)")
                        self.nameGuess = g
                        self.results.setWhoAvailable(true)
                        self.whoLookup(WhoRef(name: g.name, kind: g.kind, wiki: nil), pushCurrent: true, slide: 0)
                    } else {
                        DebugLog.log("entity check declined \"\(pending)\"")
                    }
                }
            }
        }
    }

    private func setReplaceHint() {
        let shown = selectionText.count > 28 ? String(selectionText.prefix(27)) + "…" : selectionText
        results.setHint("Right-click (or ⌥-click) a word to replace “\(shown)”")
    }

    private var currentEntry: HistoryEntry? {
        if let w = who { return HistoryEntry(word: w.name, tab: currentTab, who: w) }
        guard !currentWord.isEmpty else { return nil }
        return HistoryEntry(word: currentWord, tab: currentTab, who: nil)
    }

    // MARK: Who is this?

    private func whoLookup(_ ref: WhoRef, pushCurrent: Bool, slide: Int) {
        if pushCurrent, let cur = currentEntry, cur.who != ref {
            backStack.append(cur)
            forwardStack.removeAll()
        }
        job?.cancel(); job = nil
        whoJob?.cancel()
        token += 1
        who = ref
        currentWord = ref.name
        titleLabel.stringValue = ref.wiki ?? ref.name
        pill.setWord(ref.name)
        updateHistoryButtons()
        results.setHint("Who is this? Sourced facts only · click anything to open its source")
        results.whoReset(layout: WhoLookup.layout(for: ref.kind), slide: slide)
        let myToken = token
        let job = WhoLookup(name: ref.name, kind: ref.kind, wikiTitle: ref.wiki,
            onLayout: { [weak self] l in
                guard let self = self, self.token == myToken else { return }
                self.results.whoLayout(l)
            },
            onSection: { [weak self] sec in
                guard let self = self, self.token == myToken else { return }
                self.results.whoSection(sec)
            },
            onKind: { [weak self] k in
                guard let self = self, self.token == myToken else { return }
                self.who?.kind = k
            })
        whoJob = job
        job.start()
    }

    func resultsViewDidSelectWho(_ view: ResultsView) {
        guard who == nil else { return }
        let name = nameGuess?.name ?? NameDetector.clean(selectionText)
        guard !name.isEmpty else { return }
        whoLookup(WhoRef(name: name, kind: nameGuess?.kind ?? .unknown, wiki: nil), pushCurrent: true, slide: 0)
    }

    func resultsView(_ view: ResultsView, whoLookup name: String) {
        let n = NameDetector.clean(name)
        guard !n.isEmpty else { return }
        whoLookup(WhoRef(name: n, kind: NameDetector.detect(n)?.kind ?? .unknown, wiki: nil), pushCurrent: true, slide: 0)
    }

    func resultsView(_ view: ResultsView, whoPick wikiTitle: String) {
        var base = wikiTitle
        if let p = base.range(of: " (") { base = String(base[..<p.lowerBound]) }
        let kind = who?.kind ?? .unknown
        whoLookup(WhoRef(name: base, kind: kind, wiki: wikiTitle), pushCurrent: true, slide: 0)
    }

    func showPanel() {
        positionIfNeeded()
        if isMini { performExpand(animated: false) }
        panel.orderFrontRegardless()
        panel.invalidateShadow()
        refreshAccessBanner()
    }

    func refreshAccessBanner() {
        results.setAccessGranted(Replacer.canControl(target))
    }

    /// Debug snapshot for self-tests: panel geometry, first chip in screen (CG) coordinates, permission probe.
    func debugState(completion: @escaping ([String: Any]) -> Void) {
        var info: [String: Any] = [
            "panelVisible": panel.isVisible,
            "panelFrame": NSStringFromRect(panel.frame),
            "panelIsKey": panel.isKeyWindow,
            "probe": Replacer.probe(target),
            "selection": selectionText,
            "word": currentWord
        ]
        results.firstChip { arr in
            if let a = arr, a.count == 3, let x = (a[0] as? NSNumber)?.doubleValue, let y = (a[1] as? NSNumber)?.doubleValue {
                let wv = self.results.webView
                let viewPt = NSPoint(x: x, y: wv.isFlipped ? y : wv.bounds.height - y)
                let scr = self.panel.convertPoint(toScreen: wv.convert(viewPt, to: nil))
                let primaryH = NSScreen.screens.first?.frame.height ?? 0
                info["chipText"] = a[2]
                info["chipCG"] = [Double(scr.x), Double(primaryH - scr.y)]
            }
            completion(info)
        }
    }

    func debugClickTab(_ name: String) {
        results.webView.evaluateJavaScript("document.querySelector('.tab[data-tab=\"\(name)\"]').click()", completionHandler: nil)
    }

    func debugScroll(to y: Int) {
        results.webView.evaluateJavaScript("document.getElementById('scroll').scrollTop=\(y)", completionHandler: nil)
    }

    func openAccessSettings() {
        Replacer.isTrusted(prompt: true)
        AccessSettings.open()
        results.toast("Add WordHippo Lookup with +, then turn it on")
    }

    @objc func closePanel() {
        job?.cancel()
        job = nil
        whoJob?.cancel()
        whoJob = nil
        panel.orderOut(nil)
    }

    private func positionIfNeeded() {
        guard !positioned else { return }
        positioned = true
        var frame = NSRect(origin: .zero, size: panel.frame.size)
        if let saved = Settings.panelFrame { frame = saved }
        if !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(frame) }) || Settings.panelFrame == nil {
            let vf = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
            frame.origin = NSPoint(x: vf.maxX - frame.width - 24, y: vf.maxY - frame.height - 24)
        }
        panel.setFrame(frame, display: false)
    }

    // MARK: Mini mode

    @objc func collapse() { performCollapse(animated: true) }

    private func performCollapse(animated: Bool) {
        guard !isMini else { return }
        isMini = true
        expandedFrame = panel.frame
        header.isHidden = true
        results.webView.isHidden = true
        grip.isHidden = true
        pill.setWord(currentWord)
        pill.isHidden = false
        root.layer?.cornerRadius = 15
        let h: CGFloat = 30
        let f = NSRect(x: expandedFrame.minX, y: expandedFrame.maxY - h, width: pill.idealWidth, height: h)
        panel.minSize = NSSize(width: 60, height: h)
        panel.setFrame(f, display: true, animate: animated)
        panel.invalidateShadow()
    }

    @objc func expand() { performExpand(animated: true) }

    private func performExpand(animated: Bool) {
        guard isMini else { return }
        isMini = false
        let cur = panel.frame
        let size = expandedFrame.size
        var f = NSRect(x: cur.minX, y: cur.maxY - size.height, width: size.width, height: size.height)
        if let vf = (panel.screen ?? NSScreen.main)?.visibleFrame {
            f.origin.x = min(max(f.origin.x, vf.minX), vf.maxX - f.width)
            f.origin.y = min(max(f.origin.y, vf.minY), vf.maxY - f.height)
        }
        pill.isHidden = true
        header.isHidden = false
        results.webView.isHidden = false
        grip.isHidden = false
        root.layer?.cornerRadius = 12
        panel.minSize = NSSize(width: 300, height: 300)
        panel.setFrame(f, display: true, animate: animated)
        panel.invalidateShadow()
    }

    // MARK: Lookup (streaming)

    private func lookup(word: String, tab: LookupTab, pushCurrent: Bool, slide: Int) {
        if pushCurrent, let cur = currentEntry,
           (cur.who != nil || currentWord.lowercased() != word.lowercased() || currentTab != tab) {
            backStack.append(cur)
            forwardStack.removeAll()
        }
        if who != nil { setReplaceHint() }
        who = nil
        whoJob?.cancel()
        whoJob = nil
        currentWord = word
        currentTab = tab
        Settings.lastTab = tab
        titleLabel.stringValue = word
        pill.setWord(word)
        updateHistoryButtons()

        job?.cancel()
        job = nil
        token += 1
        let myToken = token

        // 1. Immediately: skeleton (or cached results) — before any network traffic.
        results.reset(tab: tab, slide: slide)
        let key = WordUtil.cacheKey(word: word, tab: tab)
        let cached = cache.get(key)
        if let c = cached { results.replaceAll(c.events) }

        // 2. Stream. With a cache hit the stream is a silent background refresh.
        var received = 0
        job = client.lookup(
            word: word,
            tab: tab,
            onEvents: { [weak self] events in
                guard let self = self, self.token == myToken else { return }
                received += events.count
                if cached == nil { self.results.append(events) }
            },
            onFinish: { [weak self] result in
                guard let self = self, self.token == myToken else { return }
                self.job = nil
                switch result {
                case .success(let all):
                    if !all.isEmpty { self.cache.put(key, events: all) }
                    if let c = cached {
                        if !all.isEmpty && all != c.events { self.results.replaceAll(all) }
                    } else {
                        self.results.finish()
                    }
                case .failure(let error):
                    if cached == nil {
                        if received > 0 { self.results.finish() } else { self.results.fail(PanelController.describe(error)) }
                    }
                }
            })
    }

    private static func describe(_ error: Error) -> String {
        if let e = error as? LookupError { return e.message }
        if let u = error as? URLError {
            switch u.code {
            case .notConnectedToInternet, .networkConnectionLost: return "You appear to be offline."
            case .timedOut: return "WordHippo timed out."
            default: break
            }
        }
        return "Couldn’t reach WordHippo."
    }

    @objc private func goBack() { navigateHistory(-1) }
    @objc private func goForward() { navigateHistory(1) }

    private func navigateHistory(_ direction: Int) {
        if direction < 0 {
            guard let prev = backStack.popLast() else { return }
            if let cur = currentEntry { forwardStack.append(cur) }
            open(prev, slide: -1)
        } else if direction > 0 {
            guard let next = forwardStack.popLast() else { return }
            if let cur = currentEntry { backStack.append(cur) }
            open(next, slide: 1)
        }
    }

    private func open(_ e: HistoryEntry, slide: Int) {
        if let w = e.who { whoLookup(w, pushCurrent: false, slide: slide) }
        else { lookup(word: e.word, tab: e.tab, pushCurrent: false, slide: slide) }
    }

    private func updateHistoryButtons() {
        backButton.isHidden = backStack.isEmpty
        forwardButton.isHidden = forwardStack.isEmpty
    }

    // MARK: ResultsViewDelegate

    func resultsView(_ view: ResultsView, didSelectTab tab: LookupTab) {
        if let w = who {
            // Leaving "Who is this?" for WordHippo (the toggle).
            let word = WordUtil.normalize(nameGuess?.name ?? w.name)
            guard !word.isEmpty else { return }
            lookup(word: word, tab: tab, pushCurrent: true, slide: 0)
            return
        }
        guard tab != currentTab, !currentWord.isEmpty else { return }
        lookup(word: currentWord, tab: tab, pushCurrent: false, slide: 0)
    }

    func resultsView(_ view: ResultsView, lookup word: String) {
        let w = WordUtil.normalize(word)
        guard !w.isEmpty else { return }
        lookup(word: w, tab: currentTab, pushCurrent: true, slide: 0)
    }

    func resultsViewDidRequestRetry(_ view: ResultsView) {
        if let w = who { whoLookup(w, pushCurrent: false, slide: 0); return }
        guard !currentWord.isEmpty else { return }
        lookup(word: currentWord, tab: currentTab, pushCurrent: false, slide: 0)
    }

    func resultsView(_ view: ResultsView, navigateHistory direction: Int) {
        navigateHistory(direction)
    }

    func resultsViewDidRequestOpenAccessSettings(_ view: ResultsView) {
        openAccessSettings()
    }

    func resultsView(_ view: ResultsView, replaceWith text: String) {
        let adapted = WordUtil.matchCase(selection: selectionText, replacement: text)
        performReplace(adapted)
    }

    func resultsView(_ view: ResultsView, showMenuForText text: String, lookup: String, at point: CGPoint) {
        DebugLog.log("menu for word=\(text) lookup=\(lookup) at=\(Int(point.x)),\(Int(point.y))")
        let adapted = WordUtil.matchCase(selection: selectionText, replacement: text)
        var items: [[String: Any]] = [
            ["label": "Replace with “\(adapted)”", "action": "replace", "arg": adapted, "bold": true]
        ]
        if adapted != text {
            items.append(["label": "Replace with “\(text)” (as listed)", "action": "replace", "arg": text])
        }
        items.append(["label": "Copy “\(text)”", "action": "copy", "arg": text])
        items.append(["sep": true])
        items.append(["label": "Look up “\(lookup)”", "action": "lookup", "arg": lookup])
        items.append(["label": "Open on WordHippo.com", "action": "open", "arg": lookup])
        results.showMenu(at: point, items: items)
    }

    func resultsView(_ view: ResultsView, menuAction action: String, arg: String) {
        switch action {
        case "replace":
            performReplace(arg)
        case "copy":
            Replacer.writeClipboard(arg)
            DebugLog.log("copy \"\(arg)\" clipboard now=\"\(NSPasteboard.general.string(forType: .string) ?? "nil")\"")
            results.toast("Copied “\(arg)”")
        case "lookup":
            lookup(word: WordUtil.normalize(arg), tab: currentTab, pushCurrent: true, slide: 0)
        case "open":
            NSWorkspace.shared.open(WordUtil.url(word: arg, tab: currentTab))
        default:
            break
        }
    }

    func performReplace(_ text: String, verify: Bool = true) {
        replacer.replace(with: text, target: target, reselect: Settings.reselectAfterReplace,
                         expected: verify ? selectionText : "") { [weak self] outcome in
            guard let self = self else { return }
            DebugLog.log("replace outcome=\(outcome)")
            switch outcome {
            case .replaced:
                self.selectionText = text
                self.results.toast("Replaced with “\(text)”")
            case .pasted:
                self.selectionText = text
                self.results.toast("Pasted “\(text)” (also on clipboard)")
            case .copiedOnly:
                self.refreshAccessBanner()
                self.results.toast("Copied “\(text)” — press ⌘V")
            case .selectionChanged:
                self.results.toast("“\(self.selectionText)” is no longer selected — copied “\(text)”, press ⌘V")
            }
        }
    }

    // MARK: NSWindowDelegate — remember position & size

    func mouseEntered(with event: NSEvent) { refreshAccessBanner() }

    func windowDidMove(_ notification: Notification) { saveFrame() }
    func windowDidResize(_ notification: Notification) { saveFrame() }

    private func saveFrame() {
        guard !isMini, panel.isVisible else { return }
        Settings.panelFrame = panel.frame
    }
}

private extension NSFont {
    func withWeight(_ weight: NSFont.Weight) -> NSFont {
        return NSFont.systemFont(ofSize: pointSize, weight: weight)
    }
}
