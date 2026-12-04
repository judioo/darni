import Foundation
import SidebarModel

/// Whose data a clear is for.
enum BrowsingDataClearScope: Equatable {
    /// The command bar's Clear History: Darni's history of every profile.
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
/// Kept, as the person's own lists: open and pinned tabs, folders, Favorites,
/// the Archive, Little Darni windows and their archive. Settings says so
/// (`clearKeepsNote`).
extension BrowserViewModel {
    /// Settings' line under Clear Browsing Data.
    static let clearKeepsNote = "Clearing also forgets recently closed tabs. Open and pinned tabs, folders, Favorites and the Archive stay, and the Archive includes tabs you closed."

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

        let forgotten = scope.profileID.map { store.forgetClosedTabs(ofProfile: $0) } ?? store.forgetAllClosedTabs()
        // Written now, not at the next save: the file holds the addresses too.
        if forgotten > 0 { persistence.flush() }
        SidebarBackup.forgetClosedTabs(besides: persistence.fileURL, ofProfile: scope.profileID)
    }
}
