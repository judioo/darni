import Foundation
import SidebarModel

/// Whose data a clear is for.
enum BrowsingDataClearScope: Equatable {
    /// The command bar's Clear Command Bar History: Darni's history of every
    /// profile. It never takes the Archive: it asks nothing and its name
    /// doesn't say so (security CL-01 addendum).
    case everyProfile
    /// Clear Browsing Data, opened in this profile's (or container's) storage.
    case profile(Profile.ID)

    var profileID: Profile.ID? {
        if case .profile(let id) = self { return id }
        return nil
    }
}

/// What clearing history or browsing data forgets of the addresses Darni keeps
/// itself (security CL-01). The engine clears its own history, cookies and
/// caches; this is the rest. Both clear paths, and any later one, call
/// `forgetClearedBrowsingData(_:)`.
///
/// Forgotten, for the scope's profile (all of them for `.everyProfile`):
/// - the closed tabs ⇧⌘T reopens (`sidebar.json`, written at once, and every
///   copy of it Darni keeps: `Backups/sidebar-*.json`,
///   `sidebar.before-arc-twin-repair-*.json`, `sidebar.corrupt-*.json`);
/// - the command bar's history and its ranking (`History.json`, written at once);
/// - the "opened in Darni" marks (`TabOpened.json`, written at once).
///
/// Forgotten for every profile, whatever the scope: the Task Manager's closed
/// tabs (kept 10 minutes, in memory only). Its rows don't record a profile,
/// and keeping another profile's would mean keeping cleared ones too.
///
/// Neither path knows a time range: the command bar clears all of it, and the
/// engine's Clear Browsing Data page doesn't tell Darni what the person chose
/// (or whether they confirmed). So everything of the scope goes, all time:
/// leaving a cleared address behind is the wrong direction.
///
/// With "Also clear the Archive" (on by default, per profile), and only on
/// Clear Browsing Data, where the tick is shown: that profile's archived tabs,
/// in `sidebar.json` and its copies. The command bar's clear never takes the
/// Archive, whatever the ticks say. A full clear
/// also deletes damaged copies of `sidebar.json` that are not JSON at all; a
/// profile's clear leaves them, as nothing in them can be told apart. After
/// any clear, the icons of hosts nothing in the sidebar names go from
/// `Favicons/`.
///
/// With "Also clear Always use Reader sites" (on by default, per profile, as
/// iOS's "Also clear site settings", 7e), and only on Clear Browsing Data: the
/// sites set to Always use Reader and their Reader looks
/// (`rearc.reader.alwaysSites`). The list is kept for every profile on this
/// Mac, so a profile's clear takes all of it; the tick's note says so. The
/// command bar's clear never takes it (security's should, 2026-12-07).
///
/// Kept, as the person's own lists: open and pinned tabs, folders, Favorites,
/// Little Darni windows and their archive, and the Archive when its tick is
/// off or the clear is the command bar's. Settings says so (`ClearBrowsingDataText.keeps(clearingArchive:)`).
extension BrowserViewModel {
    func forgetClearedBrowsingData(_ scope: BrowsingDataClearScope) {
        taskManager.forgetClosedTabs()

        switch scope {
        case .everyProfile:
            clearTabOpenedMarks()
            visitHistory.removeAll()
            lastRecordedVisit = [:]
        case .profile(let profileID):
            if tabOpenedMarks.keepOnly({ self.profileID(forTabID: $0) != profileID }) {
                startTabOpenedMarksSave()
            }
            visitHistory.forgetVisits(ofProfile: profileID, defaultProfileID: store.profiles[0].id)
            lastRecordedVisit = lastRecordedVisit.filter { self.profileID(forTabID: $0.key) != profileID }
        }
        startVisitHistorySave()

        var report = BrowsingDataClearReport()
        report.closedTabs = scope.profileID.map { store.forgetClosedTabs(ofProfile: $0) } ?? store.forgetAllClosedTabs()
        let clearsArchive = archiveClearRule(scope)
        report.archivedTabs = store.forgetArchivedTabs(where: clearsArchive)
        // Written now, not at the next save: the file holds the addresses too.
        if report.closedTabs + report.archivedTabs > 0 { persistence.flush() }
        if let profileID = scope.profileID, clearPreferences.clearsReaderSites(for: profileID) {
            report.readerSites = reader.forgetAllSiteRules()
        }
        report.copies = SidebarBackup.forgetForClear(besides: persistence.fileURL, ofProfile: scope.profileID,
                                                       clearsArchive: clearsArchive, deletingDamagedCopies: scope == .everyProfile)
        // Icons of hosts nothing in the sidebar names any more.
        faviconStore.prune(keepingHosts: FaviconStore.hostsInUse(store.makeSnapshot()))
        lastBrowsingDataClear = report
        if !report.copies.deleted.isEmpty || !report.copies.unreadable.isEmpty {
            StandardError.write("[ReArc] clear: \(report.copies.deleted.count) damaged copies of the sidebar deleted, "
                + "\(report.copies.unreadable.count) unreadable left: "
                + (report.copies.deleted + report.copies.unreadable).map(\.lastPathComponent).joined(separator: ", ") + "\n")
        }
    }

    /// Whose archived tabs a clear takes, by profile (nil: an archived tab whose
    /// space is gone, which goes with the profile's). The tick applies only
    /// where it is shown: a profile's (or container's) Clear Browsing Data.
    func archiveClearRule(_ scope: BrowsingDataClearScope) -> (Profile.ID?) -> Bool {
        switch scope {
        case .profile(let profileID):
            guard clearPreferences.clearsArchive(for: profileID) else { return { _ in false } }
            return { $0 == nil || $0 == profileID }
        case .everyProfile:
            return { _ in false }
        }
    }
}

/// What a clear forgot, beyond what it always forgets.
struct BrowsingDataClearReport: Equatable {
    var closedTabs = 0
    var archivedTabs = 0
    /// Sites that were set to Always use Reader.
    var readerSites = 0
    /// The copies of the sidebar file: rewritten, damaged ones deleted or left.
    var copies = SidebarBackup.ClearedCopies()
}

/// "Also clear the Archive" and "Also clear Always use Reader sites", each one
/// tick per profile (a container has its own), on unless the person turned it
/// off. Kept on this Mac, in the app's defaults.
@Observable
final class ClearBrowsingDataPreferences {
    static let archiveKeptKey = "rearc.clearBrowsingData.archiveKeptProfiles"
    static let readerSitesKeptKey = "rearc.clearBrowsingData.readerSitesKeptProfiles"

    @ObservationIgnored let defaults: UserDefaults
    /// The profiles whose Archive a clear leaves.
    private(set) var archiveKept: Set<Profile.ID>
    /// The profiles whose clear leaves the Always use Reader sites.
    private(set) var readerSitesKept: Set<Profile.ID>

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        archiveKept = Set((defaults.stringArray(forKey: Self.archiveKeptKey) ?? []).compactMap(UUID.init(uuidString:)))
        readerSitesKept = Set((defaults.stringArray(forKey: Self.readerSitesKeptKey) ?? []).compactMap(UUID.init(uuidString:)))
    }

    func clearsReaderSites(for profileID: Profile.ID) -> Bool {
        !readerSitesKept.contains(profileID)
    }

    func setClearsReaderSites(_ clears: Bool, for profileID: Profile.ID) {
        if clears { readerSitesKept.remove(profileID) } else { readerSitesKept.insert(profileID) }
        defaults.set(readerSitesKept.map(\.uuidString).sorted(), forKey: Self.readerSitesKeptKey)
    }

    func clearsArchive(for profileID: Profile.ID) -> Bool {
        !archiveKept.contains(profileID)
    }

    func setClearsArchive(_ clears: Bool, for profileID: Profile.ID) {
        if clears { archiveKept.remove(profileID) } else { archiveKept.insert(profileID) }
        defaults.set(archiveKept.map(\.uuidString).sorted(), forKey: Self.archiveKeptKey)
    }
}
