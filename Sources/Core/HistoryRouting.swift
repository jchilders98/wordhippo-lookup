import Foundation

/// What the panel is showing. WordHippo tabs stay on `LookupTab`; reference
/// tabs never write `Settings.lastTab`.
enum PanelSurface: Equatable {
    case wordhippo(LookupTab)
    case who
    case reference(ReferenceTab)
}

/// One back/forward step. `reference` is set when the user was on Quotes,
/// Lore, or Wikiquote; otherwise the WordHippo tab (or Who?) is restored.
struct HistoryEntry: Equatable {
    var word: String
    var tab: LookupTab
    var whoName: String? = nil
    var whoWiki: String? = nil
    var reference: ReferenceTab? = nil

    var surface: PanelSurface {
        if whoName != nil { return .who }
        if let r = reference { return .reference(r) }
        return .wordhippo(tab)
    }
}

enum HistoryRouting {
    /// Subsequent hotkey / Services lookups always open WordHippo (or Who?),
    /// never a leftover Quotes/Lore/Wikiquote tab.
    static func surfaceForNewLookup(detectWho: Bool, lastWordHippoTab: LookupTab) -> PanelSurface {
        return detectWho ? .who : .wordhippo(lastWordHippoTab)
    }

    /// Selecting a reference tab must not change the remembered WordHippo tab.
    static func lastTabAfterSelecting(_ surface: PanelSurface, currentLast: LookupTab) -> LookupTab {
        switch surface {
        case .wordhippo(let tab): return tab
        case .who, .reference: return currentLast
        }
    }

    static func shouldPush(current: HistoryEntry?, next: HistoryEntry) -> Bool {
        guard let cur = current else { return false }
        return cur != next
    }
}
