#if REARC_CHROMIUM
import Darwin
import Foundation
import ReArcEngine
import SidebarModel

/// The engine's site data and connection entry points (ABI 1.83, feature
/// `site_data`; C-ABI.md "One site's cache and cookies, and the page's
/// certificate", engine patch `tab/123-site-data-and-certificate`). They are
/// newer than the header this shell builds against, so each is looked up
/// with `dlsym` and typed here, as the site permission calls are.
///
/// An engine without the feature or without both symbols clears nothing and
/// hands over no certificate: `resolve` is nil, the ⋯ menu's Clear Cache and
/// Clear Cookies are listed off, and the Secure button shows the connection
/// in a sentence without a certificate.
struct ChromiumSiteDataCalls {
    /// `void (*)(void* context, ReArcStatus status, uint64_t tab_id, uint32_t kind, const char* site, uint32_t removed)`
    typealias Cleared = @convention(c) (UnsafeMutableRawPointer?, ReArcStatus, UInt64, UInt32, UnsafePointer<CChar>?, UInt32) -> Void
    /// `ReArcStatus ReArcTabClearSiteData(uint64_t tab_id, const char* origin, uint32_t kind,
    /// ReArcSiteDataClearedCallback completion, void* context)`
    typealias Clear = @convention(c) (UInt64, UnsafePointer<CChar>?, UInt32, Cleared?, UnsafeMutableRawPointer?) -> ReArcStatus
    /// `ReArcStatus ReArcTabGetConnectionInfo(uint64_t tab_id, char** json)`
    typealias GetConnection = @convention(c) (UInt64, UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?) -> ReArcStatus

    static let symbols = ["ReArcTabClearSiteData", "ReArcTabGetConnectionInfo"]

    let clear: Clear
    let getConnection: GetConnection

    /// Both symbols, or nothing: half an interface is not used.
    static func resolve() -> ChromiumSiteDataCalls? {
        guard let found = ChromiumSymbols.resolve(symbols) else { return nil }
        return ChromiumSiteDataCalls(clear: unsafeBitCast(found[0], to: Clear.self),
                                     getConnection: unsafeBitCast(found[1], to: GetConnection.self))
    }

    /// The symbols this engine lacks (logs, and the self-test's ABI-GAP line).
    static var missingSymbols: [String] { ChromiumSymbols.missing(symbols) }
}

/// One clear's receiver, retained from the call to its completion.
private final class SiteDataReceiver {
    let origin: String
    let receive: (SiteDataClearOutcome) -> Void
    init(origin: String, receive: @escaping (SiteDataClearOutcome) -> Void) {
        self.origin = origin
        self.receive = receive
    }
}

private let siteDataCleared: ChromiumSiteDataCalls.Cleared = { context, status, tabID, kind, site, removed in
    guard let context else { return }
    let receiver = Unmanaged<SiteDataReceiver>.fromOpaque(context).takeRetainedValue()
    // The string is borrowed for the callback: copied here.
    let name = site.map { String(cString: $0) } ?? ""
    let outcome = ChromiumSiteDataChannel.outcome(status: status, kind: kind, site: name, removed: removed, origin: receiver.origin)
    // The site's name stays out of the log; the kind and the outcome are enough to follow a report.
    ChromiumLog.info("site data: tab \(tabID) clear kind \(kind): \(status.rearcName)")
    MainActor.assumeIsolated { receiver.receive(outcome) }
}

/// The one engine's site data channel. Main thread, as every ABI call.
enum ChromiumSiteDataChannel {
    private(set) static var calls: ChromiumSiteDataCalls?
    private(set) static weak var runtime: ChromiumRuntime?

    /// At `ready`, before any tab exists.
    static func register(runtime: ChromiumRuntime) {
        guard runtime.capabilities.siteData, let calls = ChromiumSiteDataCalls.resolve() else {
            let missing = ChromiumSiteDataCalls.missingSymbols
            ChromiumLog.info("site data: not in this engine (feature \(runtime.capabilities.siteData ? "advertised" : "not advertised")"
                + (missing.isEmpty ? "" : ", missing \(missing.joined(separator: ", "))")
                + "); Clear Cache and Clear Cookies are off, and Secure shows no certificate")
            return
        }
        self.calls = calls
        self.runtime = runtime
    }

    static var isUsable: Bool { calls != nil && (runtime.map { $0.isReady && !$0.isStopping } ?? false) }

    /// What a status and a completion mean (`SiteDataClearOutcome.engineAnswer`).
    static func outcome(status: ReArcStatus, kind: UInt32, site: String, removed: UInt32, origin: String) -> SiteDataClearOutcome {
        .engineAnswer(status: status, kind: kind, site: site, removed: removed, origin: origin)
    }

    static func clear(tab: UInt64, kind: SiteDataKind, origin: String, receive: @escaping (SiteDataClearOutcome) -> Void) {
        guard let calls, isUsable, tab != 0 else { return receive(.failed) }
        let receiver = Unmanaged.passRetained(SiteDataReceiver(origin: origin, receive: receive))
        let status = origin.withCString { calls.clear(tab, $0, kind.engineValue, siteDataCleared, receiver.toOpaque()) }
        if status != .rearcOK {
            // Rejected: no completion will come.
            receiver.release()
            ChromiumLog.info("site data: tab \(tab) clear kind \(kind.engineValue) rejected: \(status.rearcName)")
            receive(outcome(status: status, kind: kind.engineValue, site: "", removed: 0, origin: origin))
        }
    }

    /// The tab's connection, as the engine has it for the page shown.
    static func connectionDetails(tab: UInt64) -> SiteConnectionDetails? {
        guard let calls, isUsable, tab != 0 else { return nil }
        var json: UnsafeMutablePointer<CChar>?
        guard calls.getConnection(tab, &json) == .rearcOK, let json else { return nil }
        defer { ReArcBufferFree(json) }
        return SiteConnectionDetails(json: String(cString: json))
    }
}

extension ChromiumRuntime {
    /// At `ready`, before any tab exists.
    func registerSiteDataChannel() {
        ChromiumSiteDataChannel.register(runtime: self)
    }
}

/// The site controls' Clear Cache and Clear Cookies. The tab's ID is read at
/// the call: it is 0 before the tab exists and after it closed, and then
/// nothing is asked.
extension ChromiumEngine: SiteDataClearing {
    var canClearSiteData: Bool { ChromiumSiteDataChannel.isUsable }

    func clearSiteData(_ kind: SiteDataKind, origin: String) async -> SiteDataClearOutcome {
        await withCheckedContinuation { continuation in
            ChromiumSiteDataChannel.clear(tab: tabID, kind: kind, origin: origin) { continuation.resume(returning: $0) }
        }
    }
}

/// What the site controls' Secure button shows.
extension ChromiumEngine: ConnectionDetailsProviding {
    func connectionDetails() -> SiteConnectionDetails? {
        ChromiumSiteDataChannel.connectionDetails(tab: tabID)
    }
}
#endif
