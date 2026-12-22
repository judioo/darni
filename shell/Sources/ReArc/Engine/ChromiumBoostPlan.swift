import Foundation
import SidebarModel

/// Shell-side form of the engine's ordered `ReArcScript` plan, mapped from
/// `BoostRuntimeEntry` as engine/docs/C-ABI.md "Boost plan semantics" requires.
/// Pure Swift so the mapping is testable without a Chromium build.
enum ChromiumBoostPlan {
    struct Scope: Equatable {
        var host: String
        var pathPrefix: String
        var includeSubdomains: Bool
        var schemeMask: UInt32
    }

    struct Entry: Equatable {
        var id: String
        var scopes: [Scope]
        var runAt: UInt32
        var source: String
        var css: String
    }

    static let schemeHTTP: UInt32 = 1
    static let schemeHTTPS: UInt32 = 2
    /// WKEngine injects boost JS at document end; keep the same timing.
    static let runAtDocumentEnd: UInt32 = 1

    static func entries(from runtimeEntries: [BoostRuntimeEntry]) -> [Entry] {
        runtimeEntries
            .sorted { $0.order < $1.order }
            .compactMap(entry(from:))
    }

    // MARK: A plan the engine refuses

    /// What became of one send of a plan.
    enum SendResult: Equatable {
        /// The engine took it.
        case accepted
        /// The engine refused the whole plan for its content (invalid_argument, too_large):
        /// the next try may get in.
        case refused
        /// Anything else (busy, no tab): no other try would do better.
        case failed
    }

    /// The plans to send for `desired`, in order (seam: today's one try).
    static func tries(for desired: [Entry], keep: Set<String>, confirmed: (String) -> Bool) -> [[Entry]] {
        [desired]
    }

    /// Sends `tries` in order until the engine takes one; the plan taken (nil when
    /// none was) and how many were sent.
    static func send(_ tries: [[Entry]], _ send: ([Entry]) -> SendResult) -> (plan: [Entry]?, sent: Int) {
        var sent = 0
        for plan in tries {
            sent += 1
            switch send(plan) {
            case .accepted: return (plan, sent)
            case .refused: continue
            case .failed: return (nil, sent)
            }
        }
        return (nil, sent)
    }

    /// The desired plan a tab's engine is done trying (taken whole, taken in part, or
    /// refused on every try): it is not sent again until it changes (seam).
    struct Settled: Equatable {
        private(set) var plan: [Entry]?
        func needsSubmit(_ desired: [Entry]) -> Bool { desired != plan }
        mutating func settle(_ desired: [Entry]) { plan = desired }
        /// Seam: today nothing is tried again.
        mutating func forget() {}
    }

    static func scriptIDs(in plan: [Entry]) -> Set<String> {
        Set(plan.filter { !$0.source.isEmpty }.map(\.id))
    }

    private static func entry(from runtime: BoostRuntimeEntry) -> Entry? {
        let scopes = runtime.hostScope.compactMap(scope(from:))
        guard !scopes.isEmpty else { return nil }
        let css = BoostStyleCompiler.joinedForEngine(runtime.cssRules)
        let source = runtime.scriptUserEnabled ? (runtime.js ?? "") : ""
        guard !css.isEmpty || !source.isEmpty else { return nil }
        return Entry(
            id: runtime.packageID.uuidString.lowercased(),
            scopes: scopes,
            runAt: runAtDocumentEnd,
            source: source,
            css: css
        )
    }

    private static func scope(from rule: BoostHostRule) -> Scope? {
        var mask: UInt32 = 0
        for scheme in rule.schemes {
            switch scheme.lowercased() {
            case "http": mask |= schemeHTTP
            case "https": mask |= schemeHTTPS
            default: break
            }
        }
        guard mask != 0, !rule.host.isEmpty else { return nil }
        let includeSubdomains = rule.hostMatch == .registrable
        // The engine rejects a whole plan containing a public/private suffix, or a name
        // that is no registrable domain, with include_subdomains: the one rule leaves
        // such a scope out, and WebKit's matcher gets the same (`savedScopeRuns`).
        guard BoostScopeMatcher.savedScopeRuns(rule) else { return nil }
        return Scope(
            host: rule.host.lowercased(),
            pathPrefix: rule.pathPrefix,
            includeSubdomains: includeSubdomains,
            schemeMask: mask
        )
    }
}
