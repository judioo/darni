import Foundation
import SidebarModel

/// How an engine's page went away, and whether the shell asked for it
/// (C-ABI.md `closed_reason`: 0 the shell, 1 the page's own `window.close()`,
/// 2 the engine).
///
/// Reason 0 alone does not say "the shell did it": the engine gives it to
/// every close that comes through its close pipeline, and an extension's
/// `tabs.remove` is one of them. So the shell marks the closes it asked for
/// (`requestedByShell`), and a 0 without the mark is a page that went behind
/// the shell's back (PK-01).
struct PageClose: Equatable {
    let reason: UInt32
    /// The shell asked: this page's own close ("Leave site?" through
    /// `PageClosing`), its profile's close, or a quit. Whoever asked settles
    /// what the shell shows for the page.
    let requestedByShell: Bool

    /// The model decides what becomes of the page's row: every close but the
    /// shell's own. A reason the shell does not know is still a page gone.
    var isTheModelsToSettle: Bool { !(reason == 0 && requestedByShell) }

    /// For the log.
    var who: String {
        switch reason {
        case 0: return requestedByShell ? "the shell" : "not the shell (reason 0 with no request: an extension's tabs.remove)"
        case 1: return "the page (window.close())"
        case 2: return "the engine"
        default: return "reason \(reason)"
        }
    }
}

/// A page's normal close while it waits on the page (`PageClosing`), for an
/// engine that asks its page and hears the answer later (Chromium's
/// `ReArcTabClose`): who asked, and who hears the answer.
///
/// The person's close (⌘W) shows the page's "Leave site?". The automatic
/// unload's close has nobody at the page: the question is answered Stay with
/// nothing shown (`answersLeaveSiteWithStay`). One close is in flight at a
/// time:
/// - a second close of the person's changes nothing (as before);
/// - the automatic unload does not join a close that waits on the page;
/// - the person's close that comes while the automatic unload's waits joins
///   it: a question not put yet is theirs to answer, and their close hears
///   the page's answer first (it takes the tab's row; the unload then finds
///   nothing left to do).
struct PageCloseInFlight {
    enum Start: Equatable {
        /// Nothing was in flight: ask the engine.
        case ask
        /// A close waits on the page already, and this one waits with it (true to the caller).
        case waits
        /// Not now (false to the caller): the automatic unload leaves the page loaded.
        case refused
    }

    private(set) var isRequested = false
    private var isTheAutomaticUnloads = false
    private var completions: [(Bool) -> Void] = []

    /// A "Leave site?" that comes now is answered Stay at once, with nothing shown.
    var answersLeaveSiteWithStay: Bool { isRequested && isTheAutomaticUnloads }

    mutating func start(askingThePerson: Bool, _ completion: @escaping (Bool) -> Void) -> Start {
        guard isRequested else {
            isRequested = true
            isTheAutomaticUnloads = !askingThePerson
            completions = [completion]
            return .ask
        }
        guard askingThePerson else { return .refused }
        if isTheAutomaticUnloads {
            isTheAutomaticUnloads = false
            completions.insert(completion, at: 0)
        }
        return .waits
    }

    /// The engine did not take the request: nothing is in flight, and nobody hears an answer.
    mutating func rejected() {
        isRequested = false
        isTheAutomaticUnloads = false
        completions = []
    }

    /// The page answered: everyone who waits for it, the person's close first.
    mutating func finished() -> [(Bool) -> Void] {
        defer { rejected() }
        return completions
    }
}

/// Engines whose page can go away while the shell still holds the engine
/// (Chromium `tab.closed`). A closed page never comes back in the same
/// engine: the model drops the engine, and a fresh page is a fresh engine.
protocol PageCloseReporting: AnyObject {
    /// How the page went; nil while the engine has, or may still get, a page.
    var closedPage: PageClose? { get }
}

/// The engine tab behind one engine object: asked for once, live, then closed
/// for good.
///
/// Until 1741 a closed tab counted as "not made yet": the engine's tab ID
/// went back to 0, and the next thing that needed the tab (a view's
/// reconcile, a command, a queued load) made a new one in the same profile.
/// A private tab an extension closed came back as a blank page of the same
/// session, and a page that closed itself could be loaded again (PK-01).
/// Every caller asks through `shouldCreate`, and a closed tab answers no.
struct EngineTabLifetime: Equatable {
    enum Phase: Equatable {
        /// Not asked for yet, or the engine could not make it (it may be asked again).
        case none
        /// Asked for; its profile may still be opening.
        case creating
        case live
        case closed(PageClose)
    }

    private(set) var phase = Phase.none

    /// Whether to ask the runtime for the tab now. True once per attempt.
    mutating func shouldCreate() -> Bool {
        guard phase == .none else { return false }
        phase = .creating
        return true
    }

    /// The runtime answered the request: `made` false leaves the tab to be asked for again.
    mutating func created(_ made: Bool) {
        guard phase == .creating else { return }
        phase = made ? .live : .none
    }

    /// The engine made the tab itself (a popup, a link in a new tab) and the shell took it.
    mutating func adopted() { phase = .live }

    mutating func closed(_ close: PageClose) { phase = .closed(close) }

    var isCreating: Bool { phase == .creating }

    var closedPage: PageClose? {
        if case .closed(let close) = phase { return close }
        return nil
    }
}

/// Info lines of a close: who decided what, with page ids and counts and
/// never an address or a title (a shipped build writes them too). ⌘W in a
/// private window, a private row going and a page the shell did not close
/// each leave one, so a tab that comes back can be traced to its close.
enum CloseLog {
    /// Tests read the lines here.
    nonisolated(unsafe) static var sink: (String) -> Void = { StandardError.write("[ReArc] close: \($0)\n") }

    static func info(_ message: @autoclosure () -> String) { sink(message()) }

    static func short(_ id: UUID) -> String { String(id.uuidString.prefix(8)) }
}
