import Foundation
import SidebarModel

/// The self-test writes settings only to scratch domains: the person's own domain
/// (`com.rearc.browser`, which their running Darni reads too) is never written, not even for the
/// seconds a step runs (security, 2026-12-01). The watch keeps the domain as it was when the run
/// started and, on every in-process write to the watched store, notes which keys differ from it;
/// a key that differed at any moment fails the run, even if it was put back later. Writes to other
/// stores (the self-test's scratch domains) are counted, not judged. Key names only, never values.
///
/// The watched domain is the person's, `com.rearc.browser`, named outright
/// (security/PRE-verify-bundle-identifier.md, 8). It was the bundle's own identifier, which is
/// the same thing only in a copy with the product's identifier: in a verify copy
/// (`com.rearc.browser.verify`) the watch would have moved to that copy's domain without a
/// word, and the person's would have gone unwatched. A verify copy's own domain is not judged:
/// AppKit and Sparkle write it, and it is removed after every run (`verify-bundle.sh cleanup`).
final class SelfTestDefaultsWatch {
    /// The person's defaults domain, whatever copy runs.
    static let personDomain = BundleIdentity.ownerDefaultsDomain

    /// The store and the domain a self-test watches: always the person's domain; the store is
    /// the standard one in a copy with the product's identifier (it is that domain), and one
    /// opened on the domain by name in any other copy.
    static func personTarget(bundleIdentifier: String? = Bundle.main.bundleIdentifier) -> (store: UserDefaults, domain: String) {
        if bundleIdentifier == personDomain { return (.standard, personDomain) }
        return (UserDefaults(suiteName: personDomain) ?? .standard, personDomain)
    }

    /// The copy's own domain when it is not the person's (a verify copy's), for the log.
    static func ownDomain(bundleIdentifier: String? = Bundle.main.bundleIdentifier) -> String? {
        guard let bundleIdentifier, !bundleIdentifier.isEmpty, bundleIdentifier != personDomain else { return nil }
        return bundleIdentifier
    }

    let domain: String
    /// Named in the summary; never judged.
    private let ownDomain: String?
    private let watched: UserDefaults
    private let start: [String: Any]
    private var observer: NSObjectProtocol?
    /// A write posts its notification on the thread that wrote.
    private let lock = NSLock()
    /// Keys of the watched domain that differed from the start at some write.
    private(set) var changedKeys: Set<String> = []
    private(set) var watchedWrites = 0
    private(set) var otherWrites = 0

    /// The self-test's watch: the person's domain, in whatever copy this is.
    convenience init(bundleIdentifier: String? = Bundle.main.bundleIdentifier) {
        let target = Self.personTarget(bundleIdentifier: bundleIdentifier)
        self.init(watched: target.store, domain: target.domain, ownDomain: Self.ownDomain(bundleIdentifier: bundleIdentifier))
    }

    init(watched: UserDefaults, domain: String, ownDomain: String? = nil, center: NotificationCenter = .default) {
        self.watched = watched
        self.domain = domain
        self.ownDomain = ownDomain
        start = watched.persistentDomain(forName: domain) ?? [:]
        observer = center.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: nil) { [weak self] note in
            self?.noteWrite(to: note.object as? UserDefaults)
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    /// One write, as `UserDefaults.didChangeNotification` reports it (in-process writes only).
    func noteWrite(to store: UserDefaults?) {
        let now = store === watched ? watched.persistentDomain(forName: domain) ?? [:] : nil
        lock.lock()
        defer { lock.unlock() }
        guard let now else {
            otherWrites += 1
            return
        }
        watchedWrites += 1
        changedKeys.formUnion(Self.differing(start, now))
    }

    /// The one exception (security MERGE-f413122d..301e28d4-selftest-settings, option 1, until the
    /// verify bundle ID merges): AppKit saves frames for its own panels (the spell checker's
    /// substitutions panel) when it validates the Edit menu, under names Darni doesn't choose. Only
    /// keys that are exactly `NSWindow Frame NS…` may be excused, and only once they are back to
    /// their exact value at the start (or absent, if they were). Darni's own frame names never are.
    static let excusablePrefix = "NSWindow Frame NS"
    /// The AppKit panel keys excused at the end of the run, by name.
    private(set) var excusedKeys: [String] = []

    /// System frameworks' own keys that land in the app's domain and are no setting of Darni's,
    /// excused by exact name whatever their value (security QD-06, 12-19 RC qa1219a: the next-RC
    /// must, "excused by name"). WebKit writes its content rule list's cache version when the
    /// first WKWebView loads, in any app (other apps' domains hold the same value); no scratch
    /// domain can take it. Any other `com.apple.WebPrivacy.*` key still fails the run.
    static let systemKeys: Set<String> = ["com.apple.WebPrivacy.DefaultContentRuleListVersion"]
    /// The system keys this run changed and that were excused, by name.
    private(set) var excusedSystemKeys: [String] = []

    /// Nil when the watched domain was never changed; else why the run fails. Looks once more at
    /// the end, so a change no notification reported is caught too. `excusing` names the keys put
    /// back before this call (`AppKitWindowFrames.restore()`); of those, only AppKit's own panel
    /// keys that now equal their start value are excused.
    func finish(excusing putBack: [String] = []) -> String? {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        let now = watched.persistentDomain(forName: domain) ?? [:]
        lock.lock()
        defer { lock.unlock() }
        changedKeys.formUnion(Self.differing(start, now))
        for key in changedKeys.sorted() where Self.systemKeys.contains(key) {
            changedKeys.remove(key)
            excusedSystemKeys.append(key)
        }
        for key in putBack where key.hasPrefix(Self.excusablePrefix) && changedKeys.contains(key) && Self.same(start[key], now[key]) {
            changedKeys.remove(key)
            excusedKeys.append(key)
        }
        guard !changedKeys.isEmpty else { return nil }
        return "the self-test wrote the person's \(domain): \(changedKeys.sorted().joined(separator: ", ")) "
            + "(every setting a step changes belongs in a scratch domain)"
    }

    /// A line for the log: what was written where.
    var summary: String {
        "\(domain): \(watchedWrites) write(s) seen, \(changedKeys.isEmpty ? "no key changed" : "\(changedKeys.count) key(s) changed"); "
            + "\(otherWrites) write(s) to other stores (scratch domains"
            + (ownDomain.map { ", and this copy's own domain \($0), which is not judged and is removed after the run" } ?? "") + ")"
            + (excusedKeys.isEmpty ? "" : "; AppKit panel frames put back to their start value and excused: \(excusedKeys.joined(separator: ", "))")
            + (excusedSystemKeys.isEmpty ? "" : "; system keys excused by name: \(excusedSystemKeys.joined(separator: ", "))")
    }

    /// Both absent, or both present and equal.
    static func same(_ a: Any?, _ b: Any?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case let (x?, y?): return (x as AnyObject).isEqual(y)
        default: return false
        }
    }

    static func differing(_ a: [String: Any], _ b: [String: Any]) -> Set<String> {
        Set(a.keys).union(b.keys).filter { key in
            switch (a[key], b[key]) {
            case (nil, nil): return false
            case let (x?, y?): return !(x as AnyObject).isEqual(y)
            default: return true
            }
        }
    }
}
