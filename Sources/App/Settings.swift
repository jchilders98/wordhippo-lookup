import Cocoa

enum Settings {
    private static let d = UserDefaults.standard

    /// After pasting a replacement, re-select it so the next click in the panel replaces it again.
    static var reselectAfterReplace: Bool {
        get { return (d.object(forKey: "reselectAfterReplace") as? Bool) ?? true }
        set { d.set(newValue, forKey: "reselectAfterReplace") }
    }
    /// Off by default. `defaults write com.jeffchilders.wordhippolookup debugHooks -bool true` enables the
    /// wordhippo-debug:// URL commands used for self-tests (state / lookup / replace / copy).
    static var debugHooks: Bool { return d.bool(forKey: "debugHooks") }
    static var lastTab: LookupTab {
        get { return LookupTab(rawValue: d.string(forKey: "lastTab") ?? "") ?? .synonyms }
        set { d.set(newValue.rawValue, forKey: "lastTab") }
    }
    static var explainedAccessibility: Bool {
        get { return d.bool(forKey: "explainedAccessibility") }
        set { d.set(newValue, forKey: "explainedAccessibility") }
    }
    static var panelFrame: NSRect? {
        get {
            guard let s = d.string(forKey: "panelFrame") else { return nil }
            let r = NSRectFromString(s)
            return (r.width > 100 && r.height > 100) ? r : nil
        }
        set { d.set(newValue.map { NSStringFromRect($0) }, forKey: "panelFrame") }
    }
    /// Show "Who is this?" instead of WordHippo when the selection is a person / organization name.
    static var detectNames: Bool {
        get { return (d.object(forKey: "detectNames") as? Bool) ?? true }
        set { d.set(newValue, forKey: "detectNames") }
    }
    /// OpenFEC key. DEMO_KEY works for a handful of lookups per hour; a free key (api.data.gov/signup) gives 1,000/hour.
    static var fecAPIKey: String {
        get { let k = (d.string(forKey: "fecAPIKey") ?? "").trimmingCharacters(in: .whitespaces); return k.isEmpty ? "DEMO_KEY" : k }
        set { d.set(newValue.trimmingCharacters(in: .whitespaces), forKey: "fecAPIKey") }
    }
}
