import Foundation

// The sidebar selection menu's Sleep N Tabs and Unload N Tabs (owner,
// 2026-11-28). Each tab of the selection goes through the same checks as the
// single tab's Sleep Tab and Unload Tab; a tab in use is skipped, never
// forced. N counts only the tabs the item will act on: the menu promises no
// more than it does, and the toast afterwards says how many were skipped and
// why. Tabs already asleep or unloaded (or never loaded) are neither counted
// nor reported as skipped: there is nothing to do to them. The item is off
// when no tab of the selection can take it, with the reason as its tooltip.

/// Sleep or Unload, on several tabs at once.
public enum TabBatchAction: Equatable, Sendable {
    case sleep, unload
}

/// Why a tab of the selection was left as it was: it refused, in the words of
/// its single-tab check.
public enum TabBatchSkip: Hashable, Sendable {
    case onScreen
    /// Sound, camera or microphone, a share, a download or a question.
    case inUse(TabKeptAwakeReason)
    /// Still loading: the automatic unload waits for it too.
    case loading
    /// The engine has no freeze (WebKit, or Chromium without `tab_freeze`).
    case cannotFreeze
    /// The engine said "not now", or the page is not one tab sleep looks after.
    case busy

    /// The reason as the toast and the tooltip list it.
    public var phrase: String {
        switch self {
        case .onScreen: return "on screen"
        case .inUse(let reason):
            switch reason {
            case .playingSound: return "playing sound"
            case .capturing: return "camera or mic"
            case .shared: return "shared"
            case .usingDevice: return "using a device"
            case .downloading: return "downloading"
            case .waitingForAnswer: return "waiting for you"
            case .notifications: return "notifications"
            }
        case .loading: return "loading"
        case .cannotFreeze: return "can't freeze"
        case .busy: return "busy"
        }
    }

    /// "on screen, playing sound": each reason once, the most frequent first
    /// (ties in the order met); past two, "and more".
    public static func summary(_ skips: [TabBatchSkip]) -> String {
        var counts: [TabBatchSkip: Int] = [:]
        var order: [TabBatchSkip] = []
        for skip in skips {
            if counts[skip] == nil { order.append(skip) }
            counts[skip, default: 0] += 1
        }
        let ranked = order.enumerated()
            .sorted { (counts[$0.element]!, -$0.offset) > (counts[$1.element]!, -$1.offset) }
            .map(\.element.phrase)
        return ranked.count > 2 ? ranked.prefix(2).joined(separator: ", ") + " and more" : ranked.joined(separator: ", ")
    }
}

/// One tab, as a batch Sleep or Unload sees it before acting.
public enum TabBatchVerdict: Equatable, Sendable {
    /// The item acts on it.
    case applies
    /// Asleep already, unloaded or not loaded: nothing to do, nothing to report.
    case nothingToDo
    case skip(TabBatchSkip)

    /// The single Sleep Tab's check (`BrowserViewModel.sleepTabUnavailable`), in batch terms.
    public init(sleep refusal: TabSleepUnavailable?) {
        switch refusal {
        case nil: self = .applies
        case .notLoaded, .unloaded, .asleep: self = .nothingToDo
        case .onScreen: self = .skip(.onScreen)
        case .inUse(let reason): self = .skip(.inUse(reason))
        case .engineCannotFreeze: self = .skip(.cannotFreeze)
        case .notNow: self = .skip(.busy)
        }
    }
}

/// What a batch item will do to the selection's tabs: its title, whether it is
/// on, and its tooltip.
public struct TabBatchPlan: Equatable, Sendable {
    public var action: TabBatchAction
    /// The tabs it acts on, in sidebar order.
    public var tabs: [Tab.ID]
    /// One per tab that refused, in sidebar order.
    public var skipped: [TabBatchSkip]

    public init(action: TabBatchAction, tabs: [Tab.ID] = [], skipped: [TabBatchSkip] = []) {
        self.action = action
        self.tabs = tabs
        self.skipped = skipped
    }

    /// Sorts each tab by its verdict.
    public init(action: TabBatchAction, verdicts: [(Tab.ID, TabBatchVerdict)]) {
        self.init(action: action)
        for (id, verdict) in verdicts {
            switch verdict {
            case .applies: tabs.append(id)
            case .skip(let skip): skipped.append(skip)
            case .nothingToDo: break
            }
        }
    }

    public var isEnabled: Bool { !tabs.isEmpty }

    /// "Sleep 3 Tabs", "Unload Tab"; "Sleep Tabs" while it is off. One tab
    /// reads as the row menu's own item, as Pin Tab and Archive Tab do there.
    public var menuTitle: String {
        let verb = action == .sleep ? "Sleep" : "Unload"
        switch tabs.count {
        case 0: return "\(verb) Tabs"
        case 1: return "\(verb) Tab"
        default: return "\(verb) \(tabs.count) Tabs"
        }
    }

    /// The tooltip: what it does and which tabs it leaves; while off, why.
    public var help: String {
        if !isEnabled {
            if !skipped.isEmpty {
                return (action == .sleep ? "None can sleep now: " : "None can unload now: ") + TabBatchSkip.summary(skipped) + "."
            }
            return action == .sleep ? "Already asleep or not loaded." : "Already unloaded or not loaded."
        }
        let what = action == .sleep ? TabSleepUnavailable.sleepHelp : TabSleepUnavailable.unloadHelp
        guard !skipped.isEmpty else { return what }
        return what + " Skips \(skipped.count): " + TabBatchSkip.summary(skipped) + "."
    }
}

/// What a batch Sleep or Unload did, for its toast.
public struct TabBatchResult: Equatable, Sendable {
    public var action: TabBatchAction
    /// Tabs put to sleep or unloaded.
    public var done: Int
    /// Tabs that refused: the plan's, and any the engine turned down.
    public var skipped: [TabBatchSkip]

    public init(action: TabBatchAction, done: Int, skipped: [TabBatchSkip]) {
        self.action = action
        self.done = done
        self.skipped = skipped
    }

    /// "Put 3 Tabs to Sleep · 2 skipped: on screen, playing sound".
    public var toast: String {
        let tabs = done == 1 ? "1 Tab" : "\(done) Tabs"
        let head: String
        switch (action, done) {
        case (.sleep, 0): head = "No Tabs Put to Sleep"
        case (.sleep, _): head = "Put \(tabs) to Sleep"
        case (.unload, 0): head = "No Tabs Unloaded"
        case (.unload, _): head = "Unloaded \(tabs)"
        }
        guard !skipped.isEmpty else { return head }
        return head + " · \(skipped.count) skipped: " + TabBatchSkip.summary(skipped)
    }

    /// The toast's symbol, as the Task Manager draws Sleep and Unload.
    public var systemImage: String {
        action == .sleep ? "moon.zzz.fill" : "arrow.down.to.line"
    }
}
