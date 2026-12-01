import Foundation

/// The self-test writes settings only to scratch domains: the person's own domain
/// (`com.rearc.browser`, which their running Darni reads too) is never written, not even for the
/// seconds a step runs (security, 2026-12-01). The watch keeps the domain as it was when the run
/// started and, on every in-process write to the watched store, notes which keys differ from it;
/// a key that differed at any moment fails the run, even if it was put back later. Writes to other
/// stores (the self-test's scratch domains) are counted, not judged. Key names only, never values.
final class SelfTestDefaultsWatch {
    let domain: String
    private let watched: UserDefaults
    private let start: [String: Any]
    private var observer: NSObjectProtocol?
    /// A write posts its notification on the thread that wrote.
    private let lock = NSLock()
    /// Keys of the watched domain that differed from the start at some write.
    private(set) var changedKeys: Set<String> = []
    private(set) var watchedWrites = 0
    private(set) var otherWrites = 0

    init(watched: UserDefaults = .standard, domain: String = Bundle.main.bundleIdentifier ?? "com.rearc.browser",
         center: NotificationCenter = .default) {
        self.watched = watched
        self.domain = domain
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

    /// Nil when the watched domain was never changed; else why the run fails. Looks once more at
    /// the end, so a change no notification reported is caught too.
    func finish() -> String? {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        let now = watched.persistentDomain(forName: domain) ?? [:]
        lock.lock()
        defer { lock.unlock() }
        changedKeys.formUnion(Self.differing(start, now))
        guard !changedKeys.isEmpty else { return nil }
        return "the self-test wrote the person's \(domain): \(changedKeys.sorted().joined(separator: ", ")) "
            + "(every setting a step changes belongs in a scratch domain)"
    }

    /// A line for the log: what was written where.
    var summary: String {
        "\(domain): \(watchedWrites) write(s) seen, \(changedKeys.isEmpty ? "no key changed" : "\(changedKeys.count) key(s) changed"); "
            + "\(otherWrites) write(s) to other stores (scratch domains)"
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
