import Cocoa
import ApplicationServices

/// Names and deep-links for the Privacy pane that gates AX / CGEvent (the old "Accessibility" permission).
/// On macOS 27 the visible name changed, which is why "Settings ▸ Accessibility" looks like the wrong page.
enum AccessSettings {
    static var paneName: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        if v.majorVersion > 27 || (v.majorVersion == 27 && v.minorVersion >= 3) { return "System & App Protection Override" }
        if v.majorVersion == 27 { return "Device Control and Data Access" }
        return "Accessibility"
    }

    static var pathDescription: String { return "System Settings ▸ Privacy & Security ▸ \(paneName)" }

    @discardableResult
    static func open() -> Bool {
        let urls = [
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility",
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        ]
        for s in urls {
            if let u = URL(string: s), NSWorkspace.shared.open(u) { return true }
        }
        return false
    }
}

/// Everything that touches other apps: reading the current selection, replacing it.
///
/// Replace strategy (macOS 27's permission model is per-target: "WordHippo Lookup can control Bear"):
///   1. Accessibility: set the target app's focused field's selected text directly. No clipboard, no key events.
///   2. Otherwise: put the word on the clipboard and send ⌘V to the target app.
///   The word is deliberately LEFT on the clipboard in step 2, so if the paste is blocked the user can just press ⌘V.
final class Replacer {
    enum Outcome { case replaced, pasted, copiedOnly, selectionChanged }

    private static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

    // MARK: Permission probes

    @discardableResult
    static func isTrusted(prompt: Bool) -> Bool {
        let opts = ["AXTrustedCheckOptionPrompt": prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(opts)
    }

    /// Can we drive this specific app? Probes with a real AX call instead of trusting a boolean.
    static func canControl(_ app: NSRunningApplication?) -> Bool {
        guard let app = resolve(target: app) else { return AXIsProcessTrusted() }
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(AXUIElementCreateApplication(app.processIdentifier),
                                                kAXFocusedUIElementAttribute as CFString, &value)
        return err != .apiDisabled
    }

    static func probe(_ app: NSRunningApplication?) -> String {
        guard let app = resolve(target: app) else { return "no-target AXIsProcessTrusted=\(AXIsProcessTrusted())" }
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(AXUIElementCreateApplication(app.processIdentifier),
                                                kAXFocusedUIElementAttribute as CFString, &value)
        var extra = ""
        if err == .success, let f = value {
            let el = unsafeBitCast(f, to: AXUIElement.self)
            var settable: DarwinBoolean = false
            let se = AXUIElementIsAttributeSettable(el, kAXSelectedTextAttribute as CFString, &settable)
            var sel: CFTypeRef?
            _ = AXUIElementCopyAttributeValue(el, kAXSelectedTextAttribute as CFString, &sel)
            extra = " selectedTextSettable=\(settable.boolValue)(err \(se.rawValue)) selectedLen=\((sel as? String)?.count ?? -1)"
        }
        return "target=\(app.bundleIdentifier ?? "?") pid=\(app.processIdentifier) AXIsProcessTrusted=\(AXIsProcessTrusted()) focusedElementErr=\(err.rawValue) postEvents=\(CGPreflightPostEventAccess())" + extra
    }

    // MARK: Replace

    /// Where the looked-up word lives in the target app: the focused field and its range at lookup time.
    /// Updated after every replace so repeated replaces keep hitting the same spot.
    private struct Anchor {
        var element: AXUIElement
        var range: CFRange
    }
    private var anchor: Anchor?

    /// Records the target's current selection (call right after a lookup starts). Never blocks for long:
    /// the AX messaging timeout is capped so a busy target can't stall the panel.
    func rememberSelection(in target: NSRunningApplication?) {
        anchor = nil
        guard let app = Replacer.resolve(target: target), let el = Replacer.focusedElement(of: app) else { return }
        AXUIElementSetMessagingTimeout(el, 0.5)
        if let r = Replacer.selectedRange(of: el), r.length > 0 {
            anchor = Anchor(element: el, range: r)
            DebugLog.log("anchor set \(r.location),\(r.length)")
        }
    }

    enum Verify { case ok, reselectedOriginal, mismatch(String), unavailable }

    /// Makes sure the text about to be overwritten is the word that was looked up (`expected`).
    /// 1. current selection == expected → fine.
    /// 2. otherwise, if the original range still holds `expected`, re-select it (caret moved, reselect off…).
    /// 3. otherwise refuse, so we never overwrite a different word.
    private func verifyTarget(_ app: NSRunningApplication, expected: String) -> Verify {
        guard let el = Replacer.focusedElement(of: app) else { return .unavailable }
        AXUIElementSetMessagingTimeout(el, 0.5)
        let want = Replacer.norm(expected)
        let cur = Replacer.selectedText(of: el) ?? ""
        if !want.isEmpty, Replacer.norm(cur) == want { return .ok }
        if let a = anchor, CFEqual(a.element, el),
           let s = Replacer.string(in: el, range: a.range), Replacer.norm(s) == want {
            var r = a.range
            if let val = AXValueCreate(.cfRange, &r),
               AXUIElementSetAttributeValue(el, kAXSelectedTextRangeAttribute as CFString, val) == .success {
                DebugLog.log("verify: selection had moved; re-selected original range \(r.location),\(r.length)")
                return .reselectedOriginal
            }
        }
        if want.isEmpty { return .ok }   // nothing to compare against (debug paths)
        return .mismatch(cur)
    }

    private static func norm(_ s: String) -> String {
        return s.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)).lowercased()
    }

    /// `expected` = the word currently standing in the document (the looked-up word, or the last replacement).
    func replace(with text: String,
                 target: NSRunningApplication?,
                 reselect: Bool,
                 expected: String = "",
                 completion: @escaping (Outcome) -> Void) {
        let dest = Replacer.resolve(target: target)
        let front = NSWorkspace.shared.frontmostApplication
        DebugLog.log("replace text=\"\(text)\" expected=\"\(expected)\" dest=\(dest?.bundleIdentifier ?? "nil") frontmost=\(front?.bundleIdentifier ?? "nil") \(Replacer.probe(dest))")

        // 0. Never overwrite a word other than the one that was looked up.
        if let dest = dest, AXIsProcessTrusted() {
            switch verifyTarget(dest, expected: expected) {
            case .mismatch(let found):
                DebugLog.log("replace refused: target selection is \"\(found)\", expected \"\(expected)\"")
                Replacer.writeClipboard(text)
                completion(.selectionChanged)
                return
            default:
                break
            }
        }

        // 1. Direct Accessibility edit of the target app (works with the per-app "control Bear" grant).
        if let dest = dest, let newRange = Replacer.setSelectedText(text, in: dest, reselect: reselect) {
            DebugLog.log("replace: done via AX selected-text")
            if let el = Replacer.focusedElement(of: dest) { anchor = Anchor(element: el, range: newRange) }
            completion(.replaced)
            return
        }

        // 2. Clipboard + ⌘V. Leave the word on the clipboard no matter what.
        Replacer.writeClipboard(text)
        var delay = 0.05
        let me = ProcessInfo.processInfo.processIdentifier
        if let t = dest, NSWorkspace.shared.frontmostApplication?.processIdentifier != t.processIdentifier {
            DebugLog.log("replace: activating \(t.bundleIdentifier ?? "?")")
            if #available(macOS 14.0, *) { t.activate() } else { t.activate(options: [.activateIgnoringOtherApps]) }
            delay = 0.3
        } else if dest == nil, NSWorkspace.shared.frontmostApplication?.processIdentifier == me {
            DebugLog.log("replace: no target and we are frontmost; leaving word on clipboard only")
            completion(.copiedOnly)
            return
        }
        let canPost = CGPreflightPostEventAccess()
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            let now = NSWorkspace.shared.frontmostApplication
            DebugLog.log("replace: posting ⌘V canPost=\(canPost) frontmost=\(now?.bundleIdentifier ?? "nil")")
            Replacer.postKey(9, flags: .maskCommand)
            if reselect && text.count <= 80 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                    for _ in 0..<text.count { Replacer.postKey(123, flags: .maskShift) }
                }
            }
            completion(canPost ? .pasted : .copiedOnly)
        }
    }

    // MARK: Reading the selection (hot-key path)

    func captureSelection(completion: @escaping (String?) -> Void) {
        if let s = Replacer.accessibilitySelectedText(), !s.isEmpty {
            completion(s)
            return
        }
        let pb = NSPasteboard.general
        let snapshot = Replacer.snapshot(pb)
        let before = pb.changeCount
        Replacer.postKey(8, flags: .maskCommand)               // ⌘C
        var attempts = 0
        func poll() {
            attempts += 1
            if pb.changeCount != before {
                let text = pb.string(forType: .string)
                Replacer.restore(snapshot, to: pb)
                completion(text)
            } else if attempts < 25 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { poll() }
            } else {
                completion(nil)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { poll() }
    }

    // MARK: AX helpers — always against a specific app, never the system-wide element.

    static func resolve(target: NSRunningApplication?) -> NSRunningApplication? {
        let me = ProcessInfo.processInfo.processIdentifier
        if let t = target, !t.isTerminated, t.processIdentifier != me { return t }
        if let id = target?.bundleIdentifier,
           let running = NSWorkspace.shared.runningApplications.first(where: {
               $0.bundleIdentifier == id && !$0.isTerminated && $0.processIdentifier != me }) {
            return running
        }
        if let f = NSWorkspace.shared.frontmostApplication, f.processIdentifier != me { return f }
        return nil
    }

    fileprivate static func focusedElement(of app: NSRunningApplication) -> AXUIElement? {
        var focused: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(AXUIElementCreateApplication(app.processIdentifier),
                                                kAXFocusedUIElementAttribute as CFString, &focused)
        guard err == .success, let f = focused else {
            DebugLog.log("AX focused element unavailable err=\(err.rawValue)")
            return nil
        }
        return unsafeBitCast(f, to: AXUIElement.self)
    }

    fileprivate static func selectedRange(of el: AXUIElement) -> CFRange? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXSelectedTextRangeAttribute as CFString, &v) == .success,
              let raw = v, CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(unsafeBitCast(raw, to: AXValue.self), .cfRange, &range) else { return nil }
        return range
    }

    /// Returns the range the new text now occupies, or nil if AX editing failed.
    private static func setSelectedText(_ text: String, in app: NSRunningApplication, reselect: Bool) -> CFRange? {
        guard let el = focusedElement(of: app) else { return nil }
        let before = selectedRange(of: el)
        let err = AXUIElementSetAttributeValue(el, kAXSelectedTextAttribute as CFString, text as CFTypeRef)
        DebugLog.log("AX set selected text err=\(err.rawValue) rangeBefore=\(before.map { "\($0.location),\($0.length)" } ?? "nil")")
        guard err == .success else { return nil }
        let newRange = CFRange(location: before?.location ?? 0, length: (text as NSString).length)
        if reselect, before != nil {
            var r = newRange
            if let val = AXValueCreate(.cfRange, &r) {
                _ = AXUIElementSetAttributeValue(el, kAXSelectedTextRangeAttribute as CFString, val)
            }
        }
        return newRange
    }

    private static func selectedText(of el: AXUIElement) -> String? {
        var sel: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXSelectedTextAttribute as CFString, &sel) == .success else { return nil }
        return sel as? String
    }

    /// Text at `range` in a text element (kAXStringForRangeParameterizedAttribute).
    private static func string(in el: AXUIElement, range: CFRange) -> String? {
        var r = range
        guard let val = AXValueCreate(.cfRange, &r) else { return nil }
        var out: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(el, kAXStringForRangeParameterizedAttribute as CFString, val, &out) == .success
        else { return nil }
        return out as? String
    }

    /// Debug self-test only: set the selection in `app`'s focused text field.
    static func debugSelect(in app: NSRunningApplication, start: Int, length: Int) -> Bool {
        guard let el = focusedElement(of: app) else { return false }
        var r = CFRange(location: start, length: length)
        guard let val = AXValueCreate(.cfRange, &r) else { return false }
        return AXUIElementSetAttributeValue(el, kAXSelectedTextRangeAttribute as CFString, val) == .success
    }

    /// Selected text of `app`'s focused field (used by the debug self-test to do a no-op replace).
    static func selectedText(in app: NSRunningApplication) -> String? {
        guard let el = focusedElement(of: app) else { return nil }
        var sel: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXSelectedTextAttribute as CFString, &sel) == .success else { return nil }
        return sel as? String
    }

    private static func accessibilitySelectedText() -> String? {
        let me = ProcessInfo.processInfo.processIdentifier
        guard let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != me,
              let el = focusedElement(of: front) else { return nil }
        var selected: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXSelectedTextAttribute as CFString, &selected) == .success,
              let s = selected as? String else { return nil }
        return s
    }

    // MARK: Low-level

    static func writeClipboard(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }

    private static func postKey(_ code: CGKeyCode, flags: CGEventFlags) {
        let src = CGEventSource(stateID: .combinedSessionState)
        let down = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: true)
        let up = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: false)
        down?.flags = flags
        up?.flags = flags
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }

    private typealias Snapshot = [[(NSPasteboard.PasteboardType, Data)]]

    private static func snapshot(_ pb: NSPasteboard) -> Snapshot {
        return (pb.pasteboardItems ?? []).map { item in
            item.types.compactMap { type -> (NSPasteboard.PasteboardType, Data)? in
                guard let data = item.data(forType: type) else { return nil }
                return (type, data)
            }
        }
    }

    private static func restore(_ snapshot: Snapshot, to pb: NSPasteboard) {
        pb.clearContents()
        let items: [NSPasteboardItem] = snapshot.map { pairs in
            let it = NSPasteboardItem()
            for (type, data) in pairs { it.setData(data, forType: type) }
            return it
        }
        if !items.isEmpty { pb.writeObjects(items) }
    }
}
