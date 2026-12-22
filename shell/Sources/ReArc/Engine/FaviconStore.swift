import AppKit
import Foundation
import SidebarModel

/// Icons for sidebar rows. A tab with a live page draws its own page's icon
/// (`image(forTab:url:)`), as Chrome's tab strip does. The site's icon, keyed
/// by host (`www.` stripped), is for a tab with none: unloaded, asleep, not
/// loaded yet (pinned tabs, favorites), the Archive, the command bar, and
/// across launches (Arc `SidebarItemsFaviconCache/`). Files hold the image
/// bytes as the engine delivered them.
///
/// The site's icon is only what a page shows as it loads (`recordTabIcon`):
/// an icon a script swaps in later (an unread count, an extension's mark
/// while it drives the tab) is that tab's alone. Until 2026-12-22 every icon
/// a page showed became its site's, on disk too: while Claude drove one
/// dev.azure.com tab, every dev.azure.com tab showed Claude's cursor.
@Observable
final class FaviconStore {
    /// Observed per host (`cells`), so one icon arriving redraws the rows showing that host only.
    @ObservationIgnored private var images: [String: NSImage] = [:]
    @ObservationIgnored private let cells = ObservationCells<String>()
    /// Each live tab's page icon, by tab; observed per tab (`tabCells`), so
    /// one page's icon redraws that tab's rows only.
    @ObservationIgnored private var tabImages: [UUID: NSImage] = [:]
    @ObservationIgnored private let tabCells = ObservationCells<UUID>()
    @ObservationIgnored private var tabPages: [UUID: TabPage] = [:]
    @ObservationIgnored private var missingOnDisk: Set<String> = []
    @ObservationIgnored private var loadingFromDisk: Set<String> = []
    @ObservationIgnored private let directory: URL?
    @ObservationIgnored private let ioQueue: DispatchQueue
    /// The clock a page's icons are timed by (tests set it).
    @ObservationIgnored var now: () -> Date = Date.init

    /// How long after a page's first icon its icons still count as the one
    /// it loads with: the engine may first give the icon it stored for the
    /// address, then the one the page declares; a page script may set its
    /// icon as it starts. Later changes are the page's own.
    static let loadTime: TimeInterval = 10

    /// What the store knows of a tab's current page.
    private struct TabPage {
        /// When the page showed its first icon; nil before it has.
        var firstIconAt: Date?
        /// Set at `loadTime` after the first icon, or when an extension starts
        /// controlling the tab: no later icon of this page is the site's.
        var loadTimeEnded = false
        /// The icon this page loaded with (the last one the site took from it).
        var siteImage: NSImage?
        var lastData: Data?
    }

    /// `directory` nil keeps icons in memory only.
    init(directory: URL?, ioQueue: DispatchQueue = DispatchQueue(label: "net.rearc.favicons", qos: .utility)) {
        self.directory = directory
        self.ioQueue = ioQueue
    }

    static func hostKey(for url: URL) -> String? {
        guard let host = url.host()?.lowercased(), !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    func image(for url: URL) -> NSImage? {
        guard let key = Self.hostKey(for: url) else { return nil }
        cells.access(key)
        if let cached = images[key] { return cached }
        guard let directory, !missingOnDisk.contains(key), loadingFromDisk.insert(key).inserted else { return nil }
        let file = directory.appendingPathComponent(Self.fileName(for: key))
        ioQueue.async { [weak self] in
            let image = ModelSignposts.measure(ModelSignposts.persistence, "FaviconDiskRead") {
                (try? Data(contentsOf: file)).flatMap(NSImage.init(data:))
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.loadingFromDisk.remove(key)
                // An engine icon delivered during the read is newer than disk.
                guard self.images[key] == nil else { return }
                if let image {
                    self.setImage(image, for: key)
                } else {
                    self.missingOnDisk.insert(key)
                }
            }
        }
        return nil
    }

    /// Records an engine-delivered icon for the page's host. `persist` is false
    /// for private (ephemeral) contexts.
    @discardableResult
    func store(_ data: Data, for pageURL: URL, persist: Bool = true) -> Bool {
        guard let key = Self.hostKey(for: pageURL), let image = NSImage(data: data) else { return false }
        store(image, data: data, key: key, persist: persist)
        return true
    }

    private func store(_ image: NSImage, data: Data, key: String, persist: Bool) {
        setImage(image, for: key)
        missingOnDisk.remove(key)
        guard persist, let directory else { return }
        let file = directory.appendingPathComponent(Self.fileName(for: key))
        ioQueue.async {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
    }

    // MARK: - Tabs

    /// What a tab's rows draw: its page's icon while it has one, else its site's.
    func image(forTab id: UUID, url: URL) -> NSImage? {
        tabCells.access(id)
        return tabImages[id] ?? image(for: url)
    }

    /// The tab's page shows `data` now; nil: it has no icon, as right after a
    /// navigation, and the next icon is a new page's first. The tab draws it.
    /// The site takes it, under the page's host (and the tab's address's
    /// host within the same site, `siteKeys`), only as the page's load-time icon: within
    /// `loadTime` of the page's first icon, and not while an extension
    /// controls the tab (`controlled`; `tabControlled` ends the load time).
    /// So an icon a page's script swaps in later, or an extension's mark,
    /// never becomes the icon of the site's other tabs or reaches the disk.
    /// A site icon saved wrongly before heals on the next load of its site.
    /// `persist` false keeps the site's copy in memory only.
    func recordTabIcon(_ data: Data?, tab id: UUID, pageURL: URL?, tabURL: URL?, controlled: Bool, persist: Bool = true) {
        guard let data else {
            tabPages[id] = TabPage()
            setTabImage(nil, for: id)
            return
        }
        var page = tabPages[id] ?? TabPage()
        // The same icon again (an observation with no change, a page that was asleep) changes nothing.
        guard data != page.lastData, let image = NSImage(data: data) else { return }
        page.lastData = data
        let now = now()
        let first = page.firstIconAt ?? now
        page.firstIconAt = first
        if now.timeIntervalSince(first) > Self.loadTime { page.loadTimeEnded = true }
        if !page.loadTimeEnded, !controlled {
            page.siteImage = image
            for key in Self.siteKeys(pageURL: pageURL, tabURL: tabURL) { store(image, data: data, key: key, persist: persist) }
        }
        tabPages[id] = page
        setTabImage(image, for: id)
    }

    /// The hosts a page's load-time icon is kept under: the page's, and the
    /// tab's address's when it differs but is the same site (a redirect
    /// within a site, before the tab's address follows the page). A page on
    /// another site never sets the icon of the site the address names
    /// (security, 0f44b521e). With no page address, the tab's.
    static func siteKeys(pageURL: URL?, tabURL: URL?) -> Set<String> {
        let page = pageURL.flatMap(hostKey(for:))
        let tab = tabURL.flatMap(hostKey(for:))
        guard let page else { return Set([tab].compactMap { $0 }) }
        guard let tab, tab != page,
              BoostScopeMatcher.registrableDomain(tab) == BoostScopeMatcher.registrableDomain(page) else { return [page] }
        return [page, tab]
    }

    /// An extension started controlling the tab (a chrome.debugger session):
    /// what its current page shows from now on is not its site's icon.
    func tabControlled(_ id: UUID) {
        tabPages[id, default: TabPage()].loadTimeEnded = true
    }

    /// The tab's page was put to sleep or discarded: it cannot change its icon
    /// any more (a frozen page cannot run the script that takes an
    /// extension's mark out), so the tab draws the icon the page loaded with,
    /// or its site's. The page's next new icon, once it runs again, is drawn.
    func tabPageStopped(_ id: UUID) {
        setTabImage(tabPages[id]?.siteImage, for: id)
    }

    /// The tab's page is gone (unloaded, closed): the tab draws its site's icon.
    func forgetTab(_ id: UUID) {
        tabPages[id] = nil
        setTabImage(nil, for: id)
    }

    /// Forgets every tab but `live`.
    func forgetTabs(except live: Set<UUID>) {
        for id in Set(tabPages.keys).union(tabImages.keys) where !live.contains(id) { forgetTab(id) }
    }

    private func setTabImage(_ image: NSImage?, for id: UUID) {
        guard tabImages[id] !== image else { return }
        tabImages[id] = image
        tabCells.invalidate(id)
    }

    /// After a clear: the icons of hosts nothing in the sidebar uses any more
    /// go, from memory and from disk (`hostsInUse`). Files are removed on the
    /// disk queue.
    func prune(keepingHosts hosts: Set<String>) {
        for key in images.keys where !hosts.contains(key) {
            images[key] = nil
            cells.invalidate(key)
        }
        missingOnDisk = missingOnDisk.filter { hosts.contains($0) }
        guard let directory else { return }
        let keep = Set(hosts.map(Self.fileName(for:)))
        ioQueue.async {
            let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
            for file in files where file.pathExtension == "icon" && !keep.contains(file.lastPathComponent) {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    /// Waits for the disk queue (tests).
    func waitForDisk() {
        ioQueue.sync {}
    }

    /// Every host an address in the sidebar names: open, pinned and folder
    /// tabs (their saved addresses too), Favorites, tab groups, splits, the
    /// Archive, Little Darni windows and their archive. Read from the whole
    /// snapshot, so a list added later keeps its icons without a change here.
    static func hostsInUse(_ snapshot: SidebarSnapshot) -> Set<String> {
        guard let data = try? JSONEncoder().encode(snapshot), let object = try? JSONSerialization.jsonObject(with: data) else { return [] }
        var hosts = Set<String>()
        func walk(_ value: Any) {
            switch value {
            case let string as String:
                guard string.hasPrefix("http://") || string.hasPrefix("https://"), let url = URL(string: string),
                      let key = hostKey(for: url) else { return }
                hosts.insert(key)
            case let array as [Any]: array.forEach(walk)
            case let dictionary as [String: Any]: dictionary.values.forEach(walk)
            default: break
            }
        }
        walk(object)
        return hosts
    }

    private func setImage(_ image: NSImage, for key: String) {
        images[key] = image
        cells.invalidate(key)
    }

    /// Host names map to file names with anything outside [a-z0-9.-] replaced.
    static func fileName(for key: String) -> String {
        let safe = key.map { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") ? $0 : "_" }
        return String(safe) + ".icon"
    }
}
