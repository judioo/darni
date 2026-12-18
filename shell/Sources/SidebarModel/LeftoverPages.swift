import Foundation

/// Pages the engine still has open that nothing of Darni's holds: no tab of a
/// space, Peek, Little Darni window, private window, tool, extension page or
/// spare. The Task Manager lists each one's process in Darni's own stack as
/// "Leftover page: <title>" (`TaskManagerRows.leftoverPagePrefix`).
///
/// A page's engine tab closes when the shell lets its engine go (Chromium:
/// `ChromiumRuntime.releaseTab`, from the engine object's deinit). When anything
/// still refers to an engine the shell let go, that never happens, and until
/// 2026-12-18 nothing else ever closed the page: tab sleep and the automatic
/// unload only look at the engines the sidebar's tabs hold. The owner's Darni
/// (build 2701) kept ten mail pages so for up to 36 hours, about 3 GB, while
/// the unload had freed 8 GB (`docs/releases/next/leftover-pages.md`).
///
/// The five-minute check closes such a page once it has been seen left over at
/// two checks, at least `grace` apart (`due`), as the shell's own release of
/// its engine would have: at once, with no "Leave site?" (nobody can reach the
/// page to answer). A page a window still shows is never closed (the shell
/// checks that before it asks). Keys are what the shell tells pages apart by.
public struct LeftoverPageSweep<Key: Hashable & Sendable>: Sendable {
    /// How long a page must have been left over before it is closed: longer
    /// than any hand-over the shell makes (a Peek becoming a tab, a popup being
    /// adopted, a reconcile after a sync), shorter than the check's own period.
    public static var grace: TimeInterval { 120 }

    /// When each page now left over was first seen so.
    public private(set) var firstSeen: [Key: Date] = [:]

    public init() {}

    /// Notes this check's leftovers and returns the ones to close now: seen
    /// left over at an earlier check, at least `grace` before `now`. A page
    /// held again, or gone, is forgotten; one returned here is forgotten too.
    public mutating func due(_ leftovers: Set<Key>, now: Date, grace: TimeInterval = Self.grace) -> Set<Key> {
        firstSeen = firstSeen.filter { leftovers.contains($0.key) }
        var due: Set<Key> = []
        for key in leftovers {
            guard let since = firstSeen[key] else {
                firstSeen[key] = now
                continue
            }
            if now.timeIntervalSince(since) >= grace { due.insert(key) }
        }
        for key in due { firstSeen[key] = nil }
        return due
    }

    /// When `key` was first seen left over, if it still is.
    public func leftoverSince(_ key: Key) -> Date? { firstSeen[key] }
}

/// The leftover page check's lines in `tab-sleep.log`, by the page's shell id
/// only (no address, no title), with what the shell knew of it: what the page
/// was (a tab's, a Peek's...), whether its id is still a tab of the sidebar,
/// and whether that tab has another page now. The next report can be read
/// from these, as the unload's own lines are.
public enum LeftoverPageJournal {
    public struct Facts: Equatable, Sendable {
        /// "tab", "peek", "little-darni", "private".
        public var role: String
        /// The page's shell id is a tab of the sidebar now.
        public var isSidebarTab: Bool
        /// That tab has a page of its own now, another than this one.
        public var tabHasAnotherPage: Bool
        /// How long it was seen left over before it closed, in whole seconds.
        public var leftoverFor: TimeInterval

        public init(role: String, isSidebarTab: Bool, tabHasAnotherPage: Bool, leftoverFor: TimeInterval) {
            self.role = role
            self.isSidebarTab = isSidebarTab
            self.tabHasAnotherPage = tabHasAnotherPage
            self.leftoverFor = leftoverFor
        }

        var said: String {
            let tab = !isSidebarTab ? "not a sidebar tab" : tabHasAnotherPage ? "its tab has another page" : "its tab has no page"
            return "\(role) page, \(tab), left over \(Int(leftoverFor.rounded(.down))) s"
        }
    }

    public static func closed(_ id: UUID, _ facts: Facts) -> String {
        "page \(id.uuidString) held by nothing of Darni's (\(facts.said)); closed"
    }

    /// A window shows the page though nothing of the model holds it: never closed, said once a check.
    public static func keptOnScreen(_ id: UUID, _ facts: Facts) -> String {
        "page \(id.uuidString) held by nothing of Darni's (\(facts.said)) but a window shows it; kept"
    }

    /// An engine the engine host kept for a tab under a profile that is not the tab's now, or for a tab that left the sidebar: dropped.
    public static func staleTabEngineDropped(_ id: UUID, tabIsInSidebar: Bool) -> String {
        "tab \(id.uuidString) engine of \(tabIsInSidebar ? "another profile than the tab's now" : "a tab no longer in the sidebar") dropped"
    }
}
