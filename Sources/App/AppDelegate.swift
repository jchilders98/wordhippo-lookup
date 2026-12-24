import Cocoa
import ServiceManagement
import os.log

private let appLog = Logger(subsystem: "com.jeffchilders.wordhippolookup", category: "app")

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem?
    private let panelController = PanelController()
    private let replacer = Replacer()
    private let hotKey = HotKey()
    private var lastExternalApp: NSRunningApplication?

    private var reselectItem: NSMenuItem?
    private var loginItem: NSMenuItem?
    private var namesItem: NSMenuItem?

    // MARK: Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        // Register as the Services provider ("WordHippo" in right-click ▸ Services).
        NSApp.servicesProvider = self
        NSUpdateDynamicServices()

        setupStatusItem()
        trackFrontmostApp()

        HotKey.onPress = { [weak self] in self?.lookupFromHotKey() }
        hotKey.register()

        panelController.prewarm()
        DebugLog.log("launch pid=\(ProcessInfo.processInfo.processIdentifier) pane=\(AccessSettings.paneName) \(Replacer.probe(currentTargetApp())) log=\(DebugLog.path)")
        // In-panel banner covers the permission ask; a modal would steal focus from Bear.
    }

    // MARK: Debug URL hooks (only when `debugHooks` default is true)

    func application(_ application: NSApplication, open urls: [URL]) {
        guard Settings.debugHooks else { DebugLog.log("debug URL ignored (debugHooks off)"); return }
        for url in urls where url.scheme == "wordhippo-debug" {
            let cmd = url.host ?? ""
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let arg = { (n: String) -> String? in items.first(where: { $0.name == n })?.value }
            DebugLog.log("debug command \(cmd)")
            switch cmd {
            case "lookup":
                var t = currentTargetApp()
                if let id = arg("app"), let a = NSRunningApplication.runningApplications(withBundleIdentifier: id).first { t = a }
                panelController.present(selection: arg("word") ?? "happy", target: t)
            case "replace":
                panelController.performReplace(arg("text") ?? "joyful")
            case "replaceSame":   // replaces the target's selection with itself (no visible change)
                if let t = panelController.target, let sel = Replacer.selectedText(in: t), !sel.isEmpty, sel.count < 200 {
                    panelController.performReplace(sel, verify: false)
                } else { DebugLog.log("replaceSame: nothing selected") }
            case "copy":
                Replacer.writeClipboard(arg("text") ?? "joyful")
            case "tab":      // self-test: click a tab ("who", "synonyms", …) as the user would
                let n = arg("name") ?? ""
                if n == "who" || LookupTab(rawValue: n) != nil || ReferenceTab(rawValue: n) != nil {
                    panelController.debugClickTab(n)
                }
            case "select":   // self-test: set the target's selection (start,len) like a user click/drag
                if let t = panelController.target ?? currentTargetApp(),
                   let a = Int(arg("start") ?? ""), let l = Int(arg("len") ?? "") {
                    var tt = t
                    if let id = arg("app"), let r = NSRunningApplication.runningApplications(withBundleIdentifier: id).first { tt = r }
                    DebugLog.log("debug select \(a),\(l) ok=\(Replacer.debugSelect(in: tt, start: a, length: l))")
                }
            case "scroll":   // self-test screenshots of lower sections
                panelController.debugScroll(to: Int(arg("y") ?? "0") ?? 0)
            case "state":
                panelController.debugState { info in
                    var out = info
                    out["time"] = ISO8601DateFormatter().string(from: Date())
                    if let d = try? JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted]),
                       let lib = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first {
                        try? d.write(to: lib.appendingPathComponent("Logs/WordHippoLookup-state.json"))
                    }
                    DebugLog.log("state \(out)")
                }
            default: break
            }
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        panelController.refreshAccessBanner()
    }

    func applicationWillTerminate(_ notification: Notification) {
        hotKey.unregister()
    }

    // MARK: Services entry point  (NSMessage = "lookupWord")

    /// Called by macOS when the user picks right-click ▸ Services ▸ WordHippo.
    @objc func lookupWord(_ pboard: NSPasteboard,
                          userData: String,
                          error: AutoreleasingUnsafeMutablePointer<NSString>) {
        guard let text = pboard.string(forType: .string), !text.isEmpty else {
            error.pointee = "No text was selected." as NSString
            return
        }
        let target = currentTargetApp()
        DispatchQueue.main.async { [weak self] in
            self?.panelController.present(selection: text, target: target)
        }
    }

    // MARK: Hot key fallback (⌃⌥H) — for apps that don't offer Services (Electron, etc.)

    private func lookupFromHotKey() {
        let target = currentTargetApp()
        replacer.captureSelection { [weak self] text in
            guard let self = self else { return }
            if let t = text, !t.isEmpty {
                self.panelController.present(selection: t, target: target)
            } else {
                NSSound.beep()
            }
        }
    }

    @objc private func menuLookupSelection() {
        // Menu-bar clicks don't activate us, so the previous app is still frontmost.
        lookupFromHotKey()
    }

    @objc private func menuShowPanel() { panelController.showPanel() }

    // MARK: Frontmost-app tracking (the paste target)

    private func trackFrontmostApp() {
        let me = ProcessInfo.processInfo.processIdentifier
        if let f = NSWorkspace.shared.frontmostApplication, f.processIdentifier != me { lastExternalApp = f }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
               app.processIdentifier != me {
                self?.lastExternalApp = app
            }
        }
    }

    private func currentTargetApp() -> NSRunningApplication? {
        let me = ProcessInfo.processInfo.processIdentifier
        if let f = NSWorkspace.shared.frontmostApplication, f.processIdentifier != me { return f }
        return lastExternalApp
    }

    // MARK: Accessibility

    @objc private func menuAccessibility() {
        panelController.openAccessSettings()
    }

    // MARK: Status item

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            if let img = NSImage(systemSymbolName: "text.book.closed", accessibilityDescription: "WordHippo Lookup") {
                button.image = img
            } else {
                button.title = "Wh"
            }
            button.toolTip = "WordHippo Lookup — select text, then ⌃⌥H or right-click ▸ Services ▸ WordHippo"
        }

        let menu = NSMenu()
        menu.delegate = self
        menu.addItem(NSMenuItem(title: "Look Up Selection   ⌃⌥H", action: #selector(menuLookupSelection), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Show Panel", action: #selector(menuShowPanel), keyEquivalent: ""))
        menu.addItem(.separator())

        let reselect = NSMenuItem(title: "Re-select Word After Replacing", action: #selector(toggleReselect), keyEquivalent: "")
        menu.addItem(reselect)
        reselectItem = reselect

        let names = NSMenuItem(title: "Detect Names (Who Is This?)", action: #selector(toggleDetectNames), keyEquivalent: "")
        menu.addItem(names)
        namesItem = names
        menu.addItem(NSMenuItem(title: "FEC API Key…", action: #selector(menuFECKey), keyEquivalent: ""))

        let login = NSMenuItem(title: "Open at Login", action: #selector(toggleLogin), keyEquivalent: "")
        menu.addItem(login)
        loginItem = login

        menu.addItem(NSMenuItem(title: "Open Permission Settings…", action: #selector(menuAccessibility), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Clear Cache", action: #selector(menuClearCache), keyEquivalent: ""))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit WordHippo Lookup", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        for i in menu.items where i.action != #selector(NSApplication.terminate(_:)) { i.target = self }
        item.menu = menu
        statusItem = item
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        reselectItem?.state = Settings.reselectAfterReplace ? .on : .off
        namesItem?.state = Settings.detectNames ? .on : .off
        if #available(macOS 13.0, *) {
            loginItem?.state = (SMAppService.mainApp.status == .enabled) ? .on : .off
            loginItem?.isEnabled = true
        } else {
            loginItem?.isEnabled = false
        }
    }

    @objc private func toggleReselect() { Settings.reselectAfterReplace.toggle() }
    @objc private func toggleDetectNames() { Settings.detectNames.toggle() }

    @objc private func menuFECKey() {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = "FEC API Key"
        a.informativeText = "Political-money lookups use the free OpenFEC API. The shared DEMO_KEY allows only a few lookups per hour. Get a free personal key at api.data.gov/signup (1,000 lookups/hour) and paste it here. Leave empty to use DEMO_KEY."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        field.placeholderString = "DEMO_KEY"
        let cur = Settings.fecAPIKey
        field.stringValue = cur == "DEMO_KEY" ? "" : cur
        a.accessoryView = field
        a.addButton(withTitle: "Save")
        a.addButton(withTitle: "Cancel")
        a.addButton(withTitle: "Get a Free Key…")
        let r = a.runModal()
        if r == .alertFirstButtonReturn { Settings.fecAPIKey = field.stringValue }
        if r == .alertThirdButtonReturn, let u = URL(string: "https://api.data.gov/signup/") { NSWorkspace.shared.open(u) }
    }

    @objc private func toggleLogin() {
        guard #available(macOS 13.0, *) else { return }
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch {
            NSSound.beep()
        }
    }

    @objc private func menuClearCache() { panelController.clearCache() }
}
