#if REARC_CHROMIUM
import Darwin
import Foundation
import ReArcEngine

/// `ReArcTabDiscardAskingPage` (ABI 1.84, feature `tab_discard_asking`,
/// engine patch `tab/125-discard-asking-page`). Newer than the header this
/// shell builds against, so it is looked up with `dlsym` and typed here
/// (engine/tests/check_abi184_imports.py checks these types against the
/// header's).
struct ChromiumTabDiscardAskingCalls {
    /// `void (*ReArcDiscardCallback)(void* context, ReArcStatus status)`
    typealias Answered = @convention(c) (UnsafeMutableRawPointer?, ReArcStatus) -> Void
    /// `ReArcStatus ReArcTabDiscardAskingPage(uint64_t tab_id, ReArcDiscardCallback completion, void* context)`
    typealias DiscardAskingPage = @convention(c) (UInt64, Answered?, UnsafeMutableRawPointer?) -> ReArcStatus

    static let symbols = ["ReArcTabDiscardAskingPage"]

    let discardAskingPage: DiscardAskingPage

    static func resolve() -> ChromiumTabDiscardAskingCalls? {
        guard let found = ChromiumSymbols.resolve(symbols) else { return nil }
        return ChromiumTabDiscardAskingCalls(discardAskingPage: unsafeBitCast(found[0], to: DiscardAskingPage.self))
    }

    /// Looked up at the first use: the engine is loaded long before a tab is unloaded.
    static let shared: ChromiumTabDiscardAskingCalls? = resolve()

    /// The engine's status as the shell's outcome: OK discarded, CANCELLED the
    /// page asked to stay (or did not answer), anything else the tab changed.
    static func outcome(_ status: ReArcStatus) -> AskedDiscardOutcome {
        switch status {
        case .rearcOK: return .discarded
        case ReArcStatus(REARC_CANCELLED): return .askedToStay
        default: return .changed
        }
    }
}

/// One ask's receiver, retained from the call to its completion
/// (`ChromiumEngine.discardAskingPage`, beside `discard()`, which sets the
/// engine's discard state).
final class ChromiumDiscardAskingReceiver {
    let receive: (ReArcStatus) -> Void
    init(_ receive: @escaping (ReArcStatus) -> Void) { self.receive = receive }
}

let chromiumDiscardAskingAnswered: ChromiumTabDiscardAskingCalls.Answered = { context, status in
    guard let context else { return }
    let receiver = Unmanaged<ChromiumDiscardAskingReceiver>.fromOpaque(context).takeRetainedValue()
    MainActor.assumeIsolated { receiver.receive(status) }
}

#endif
