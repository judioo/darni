import Foundation
import SidebarModel
import WebKit

/// The WebKit data store a profile's pages keep their data in: one for each
/// profile, shared by all of the profile's pages. A private page
/// (`EngineProfileContext.isEphemeral`) is on its private session's store, in
/// memory and shared by the session's pages only; one of no session has a
/// store of its own.
///
/// In the app a profile's store is on disk (`WKWebsiteDataStore(forIdentifier:)`).
/// In a test process it is in memory, for two reasons:
///
/// - An on-disk store is a folder under the person's own `~/Library/WebKit`,
///   and nothing removes it when the test ends.
/// - WebKit's one network process takes about eleven sandbox extensions for
///   each on-disk store and keeps them until the store is removed. After about
///   180 such stores it can take no more (`sandbox_extension_consume failed: 12`
///   in its log), and from then on no download can create its file
///   (`NSURLErrorCannotCreateFile`, "Operation not permitted"). The shell's
///   tests made about 280 in a run, one for each test's new profile, and the
///   WebKit download test, which runs after them, failed. An in-memory store
///   takes none: 600 of them were made in one process and a download still
///   saved its file.
///
/// A test of the on-disk store itself sets `keepsProfilesOnDisk`, and removes
/// the stores it made (`WKWebsiteDataStore.remove(forIdentifier:)`).
///
/// Main thread only, as WebKit's stores are.
enum WebKitProfileStores {
    /// A profile's store is on disk. False in a test process, but never in a
    /// shipped build: that is decided from the signed Info.plist as well.
    static var keepsProfilesOnDisk = keepsProfilesOnDisk(shipped: ShippedBuild.current,
                                                         testProcess: ShellFileLog.isTestProcess)

    static func keepsProfilesOnDisk(shipped: Bool, testProcess: Bool) -> Bool {
        shipped || !testProcess
    }

    /// The in-memory stores in use, by profile. A store lives as long as a
    /// page of its profile does.
    private static let inMemory = NSMapTable<NSUUID, WKWebsiteDataStore>.strongToWeakObjects()

    /// The stores of the private sessions in use. A session's store lives as
    /// long as a page of the session does: the last tab of its last window
    /// takes its cookies and site data with it.
    private static let privateSessions = NSMapTable<NSUUID, WKWebsiteDataStore>.strongToWeakObjects()

    static func store(for context: EngineProfileContext, privateSession: UUID? = nil) -> WKWebsiteDataStore {
        if context.isEphemeral {
            guard let privateSession else { return .nonPersistent() }
            return shared(in: privateSessions, for: privateSession)
        }
        let id = context.websiteDataStoreIdentifier
        if keepsProfilesOnDisk { return WKWebsiteDataStore(forIdentifier: id) }
        return shared(in: inMemory, for: id)
    }

    /// The in-memory store `table` holds for `key`, made when it has none: a
    /// profile's in a test process, a private session's.
    private static func shared(in table: NSMapTable<NSUUID, WKWebsiteDataStore>, for key: UUID) -> WKWebsiteDataStore {
        if let store = table.object(forKey: key as NSUUID) { return store }
        let store = WKWebsiteDataStore.nonPersistent()
        table.setObject(store, forKey: key as NSUUID)
        return store
    }

    /// The private session ended (its last window closed): its store is no
    /// longer the session's, and what it held is removed now rather than
    /// when the last reference to it goes.
    static func endPrivateSession(_ session: UUID) {
        guard let store = privateSessions.object(forKey: session as NSUUID) else { return }
        privateSessions.removeObject(forKey: session as NSUUID)
        store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {}
    }

    /// The session has a store in use.
    static func hasPrivateSession(_ session: UUID) -> Bool {
        privateSessions.object(forKey: session as NSUUID) != nil
    }

    /// The private session whose store this is; nil for a profile's store, and
    /// for a private page of no session (a Peek's).
    static func privateSession(of store: WKWebsiteDataStore) -> UUID? {
        guard let sessions = privateSessions.keyEnumerator().allObjects as? [NSUUID] else { return nil }
        return sessions.first { privateSessions.object(forKey: $0) === store } as UUID?
    }

    /// A private page's store: in memory, and not a profile's.
    static func isPrivate(_ store: WKWebsiteDataStore) -> Bool {
        guard !store.isPersistent else { return false }
        guard let stores = inMemory.objectEnumerator() else { return true }
        return !stores.contains { $0 as AnyObject === store }
    }
}
