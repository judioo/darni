import Foundation
import SidebarModel

/// Owns one engine instance per tab and profile context, created lazily.
@Observable
final class EngineHost {
    struct TabEngineKey: Hashable {
        let tabID: Tab.ID
        let profileID: Profile.ID
    }

    struct EphemeralEngineKey: Hashable {
        let id: UUID
        let profileID: Profile.ID
    }

    struct LittleArcEngineKey: Hashable {
        let id: UUID
        let profileID: Profile.ID
    }

    /// Observed per key (`engineCells`): creating or dropping one tab's
    /// engine notifies the views that looked that tab up, not every row.
    @ObservationIgnored private var engines: [TabEngineKey: any WebEngine] = [:]
    private enum EngineCell: Hashable {
        case tab(TabEngineKey)
        case allTabs
    }
    @ObservationIgnored private let engineCells = ObservationCells<EngineCell>()
    private var ephemeralEngines: [EphemeralEngineKey: any WebEngine] = [:]
    private var littleArcEngines: [LittleArcEngineKey: any WebEngine] = [:]
    /// Blank, never-navigated contents only. At most one spare per transient
    /// role for the active profile; closing a used page always destroys it.
    @ObservationIgnored private var preparedPeek: (profileID: Profile.ID, id: UUID, engine: any WebEngine)?
    @ObservationIgnored private var preparedLittleArc: (profileID: Profile.ID, id: UUID, engine: any WebEngine)?

    func prepareTransientEngines(profileID: Profile.ID) {
        if preparedPeek?.profileID != profileID {
            let id = UUID()
            preparedPeek = (profileID, id, makeEngine(context: EngineProfileContext(profileID: profileID), role: .peek, shellID: id))
        }
        if preparedLittleArc?.profileID != profileID {
            let id = UUID()
            preparedLittleArc = (profileID, id, makeEngine(context: EngineProfileContext(profileID: profileID), role: .littleArc, shellID: id))
        }
    }

    /// The blank page kept ready with this shell ID, by what it is for
    /// ("Peek", "Little Darni"); nil for any other engine. The Task Manager
    /// lists its process in Darni's own stack, not as a tab.
    func spareName(forShellID id: UUID) -> String? { spares[id] }

    /// The blank pages kept ready now, by shell ID. One in use is no longer a spare.
    var spares: [UUID: String] {
        Dictionary(spareEngines.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
    }

    /// The blank pages kept ready now: shell ID, what each is for, and its engine.
    /// `spares` is this by shell ID.
    var spareEngines: [(id: UUID, name: String, engine: any WebEngine)] {
        var spares: [(id: UUID, name: String, engine: any WebEngine)] = []
        if let peek = preparedPeek { spares.append((peek.id, "Peek", peek.engine)) }
        if let littleArc = preparedLittleArc { spares.append((littleArc.id, "Little \(Brand.name)", littleArc.engine)) }
        return spares
    }

    /// Drops the spare whose page `engine` is (its page closed: a closed page never
    /// comes back, and the next Peek or Little Darni makes its own). False for any other engine.
    @discardableResult
    func dropSpare(_ engine: AnyObject) -> Bool {
        if let peek = preparedPeek, peek.engine === engine {
            preparedPeek = nil
            return true
        }
        if let littleArc = preparedLittleArc, littleArc.engine === engine {
            preparedLittleArc = nil
            return true
        }
        return false
    }

    /// Move the spare, including its ABI shell identity, into live ownership.
    func takePreparedLittleArc(profileID: Profile.ID) -> UUID? {
        guard let prepared = preparedLittleArc, prepared.profileID == profileID else { return nil }
        preparedLittleArc = nil
        littleArcEngines[LittleArcEngineKey(id: prepared.id, profileID: profileID)] = prepared.engine
        return prepared.id
    }

    /// WebKit engines hand their downloads to the tray (Chromium reports its own).
    @ObservationIgnored weak var downloadCenter: WebKitDownloadCenter?
    /// Where page prompts open links (the browser view model).
    @ObservationIgnored weak var linkRouter: PageLinkRouting?
    /// Permission answers, for the URL field indicator and WebKit's remembered answers.
    @ObservationIgnored weak var sitePermissions: SitePermissionsController?

    /// Favorites are global in the sidebar, but each favorite tab's engine uses
    /// the **active** profile's storage at load time (see `BrowserViewModel.profileID(for:)`).
    func engine(for tab: Tab, profileID: Profile.ID, file: StaticString = #fileID, line: UInt = #line) -> any WebEngine {
        let key = TabEngineKey(tabID: tab.id, profileID: profileID)
        defer { engineCells.access(.tab(key)) }
        if let existing = engines[key] { return existing }
        let context = EngineProfileContext(profileID: profileID)
        let created = makeEngine(context: context, role: .tab, shellID: tab.id)
        setTabEngine(created, for: key)
        Self.trace("tab engine made for '\(tab.title)' \(tab.kind) \(tab.url.absoluteString) shell \(tab.id.uuidString.prefix(8)) "
                   + "profile \(profileID.uuidString.prefix(8)) by \(file):\(line)")
        return created
    }

    /// Engine ownership in the self-test log (`REARC_CHROMIUM_TRACE`).
    static func trace(_ message: @autoclosure () -> String) {
        #if REARC_CHROMIUM
        ChromiumLog.trace(message())
        #endif
    }

    private func setTabEngine(_ engine: (any WebEngine)?, for key: TabEngineKey) {
        engines[key] = engine
        engineCells.invalidate(.tab(key))
        engineCells.invalidate(.allTabs)
    }

    /// Drops the tab engines `remove` picks, in place; nothing is notified when none goes.
    private func removeTabEngines(where remove: (TabEngineKey) -> Bool, file: StaticString = #fileID, line: UInt = #line) {
        let doomed = engines.keys.filter(remove)
        guard !doomed.isEmpty else { return }
        for key in doomed {
            Self.trace("tab engine dropped: shell \(key.tabID.uuidString.prefix(8)) profile \(key.profileID.uuidString.prefix(8)) by \(file):\(line)")
            setTabEngine(nil, for: key)
        }
    }

    /// Tests make every engine themselves here (a tab's, a private page's, a Peek's), so the
    /// model's own paths to a new engine are what they count. Nil outside tests.
    @ObservationIgnored var makeEngineForTesting: ((EngineProfileContext, EngineRole, UUID, UUID?) -> any WebEngine)?
    /// Tests stand in for Chromium's WebUI here, so its pages' rows and commands run with no
    /// engine. Nil outside tests.
    @ObservationIgnored var navigationSchemesForTesting: NavigationURLPolicy.EngineSchemes?

    /// The single place that picks the concrete engine type (`EngineChoice`).
    /// In a Chromium build a page is Chromium whenever the engine runs in the
    /// process, before ready and during a quit included (its tab waits);
    /// WebKit only where Chromium does not run, and that is logged.
    ///
    /// Storage follows `EngineProfileContext` on both engines: WKEngine keeps
    /// one `WKWebsiteDataStore` per profile (non-persistent when ephemeral), and
    /// ChromiumEngine opens one named engine profile per shell profile, or an
    /// off-the-record profile for an ephemeral context (`ChromiumProfileKey`).
    /// `privateSession` groups the engines of one private browsing session
    /// into one off-the-record context (Chromium) or one non-persistent store
    /// (WebKit; an ephemeral engine of no session has a store of its own).
    private func makeEngine(
        context: EngineProfileContext,
        role: EngineRole,
        shellID: UUID,
        privateSession: UUID? = nil
    ) -> any WebEngine {
        let engine = makeConcreteEngine(context: context, role: role, shellID: shellID, privateSession: privateSession)
        let prompts = engine.pagePrompts
        prompts.role = role
        prompts.ownerTabID = role == .tab ? shellID : nil
        prompts.profileID = context.profileID
        prompts.privateSession = context.isEphemeral ? (privateSession ?? shellID) : nil
        prompts.router = linkRouter
        prompts.sitePermissions = sitePermissions
        return engine
    }

    private func makeConcreteEngine(
        context: EngineProfileContext,
        role: EngineRole,
        shellID: UUID,
        privateSession: UUID?
    ) -> any WebEngine {
        if let makeEngineForTesting { return makeEngineForTesting(context, role, shellID, privateSession) }
        #if REARC_CHROMIUM
        let runtime = ChromiumRuntime.shared
        if EngineChoice(chromiumBuild: true, stage: runtime.stage) == .chromium {
            return ChromiumEngine(runtime: runtime, context: context, role: role, shellID: shellID, privateSession: privateSession)
        }
        ChromiumLog.info("WebKit engine made for a \(role) page in a Chromium build: the engine is \(runtime.stage)")
        #endif
        let engine = WKEngine(context: context, privateSession: privateSession)
        engine.downloadCenter = downloadCenter
        engine.shellID = shellID
        return engine
    }

    /// Engine for a private window's tab. Not cached: the window owns it, and its
    /// storage is off the record under `parentProfileID`, shared with the other pages of `session`.
    func privateEngine(session: UUID, parentProfileID: Profile.ID, shellID: UUID) -> any WebEngine {
        let context = EngineProfileContext(profileID: parentProfileID, isEphemeral: true)
        return makeEngine(context: context, role: .privateWindow, shellID: shellID, privateSession: session)
    }

    /// URLs the running engine admits beyond the base set; Chromium WebUI and
    /// view-source need ABI 1.5 with `navigation_extended`.
    var navigationSchemes: NavigationURLPolicy.EngineSchemes {
        if let navigationSchemesForTesting { return navigationSchemesForTesting }
        #if REARC_CHROMIUM
        if let runtime = ChromiumRuntime.running {
            return runtime.capabilities.navigationSchemes
        }
        #endif
        return []
    }

    /// Hidden pages can be frozen before they are unloaded (Chromium `tab_freeze`, ABI 1.71).
    var supportsTabFreezing: Bool {
        #if REARC_CHROMIUM
        return ChromiumRuntime.running?.capabilities.tabFreeze ?? false
        #else
        return false
        #endif
    }

    /// The app carries Darni's AppleScript dictionary (bundle-chromium.sh), so
    /// Settings offers "Allow other apps to control Darni". A build without it
    /// (the WebKit app, a bare `swift run`) has nothing to switch on.
    var supportsOtherAppsControl: Bool {
        Bundle.main.object(forInfoDictionaryKey: "OSAScriptingDefinition") as? String == "Darni.sdef"
    }

    /// Tests say what the engine can do; nil asks the running engine.
    var liveVideoSupportOverride: Bool?

    /// PiP video plays in shell views (Chromium `pip_embedded`, ABI 1.43).
    var supportsLiveVideo: Bool {
        if let liveVideoSupportOverride { return liveVideoSupportOverride }
        #if REARC_CHROMIUM
        return ChromiumRuntime.running?.capabilities.pipEmbedded ?? false
        #else
        return false
        #endif
    }

    /// Binds an engine the shell did not create (a Chromium-created tab) to a sidebar tab.
    func adopt(_ engine: any WebEngine, for tab: Tab, profileID: Profile.ID) {
        let prompts = engine.pagePrompts
        prompts.role = .tab
        prompts.ownerTabID = tab.id
        prompts.profileID = profileID
        prompts.router = linkRouter
        prompts.sitePermissions = sitePermissions
        setTabEngine(engine, for: TabEngineKey(tabID: tab.id, profileID: profileID))
    }

    /// Prompt identity for an engine made outside `makeEngine` (an adopted private-window popup).
    func configurePrompts(of engine: any WebEngine, role: EngineRole, profileID: Profile.ID, privateSession: UUID?) {
        let prompts = engine.pagePrompts
        prompts.role = role
        prompts.ownerTabID = nil
        prompts.profileID = profileID
        prompts.privateSession = privateSession
        prompts.router = linkRouter
        prompts.sitePermissions = sitePermissions
    }

    func engine(forTabID id: Tab.ID, profileID: Profile.ID) -> (any WebEngine)? {
        let key = TabEngineKey(tabID: id, profileID: profileID)
        engineCells.access(.tab(key))
        return engines[key]
    }

    func allTabEngines() -> [(Tab.ID, Profile.ID, any WebEngine)] {
        engineCells.access(.allTabs)
        return engines.map { (key, engine) in (key.tabID, key.profileID, engine) }
    }

    /// The sidebar tab `engine` shows; nil for an engine of no tab (a peek, a
    /// Little Arc, a private window) or none at all.
    func tabID(showing engine: AnyObject?) -> Tab.ID? {
        guard let engine else { return nil }
        return allTabEngines().first { ($0.2 as AnyObject) === engine }?.0
    }

    /// Drops cached engines for the given tab ids (all profile contexts).
    func evictEngines(forTabIDs ids: [Tab.ID]) {
        let idSet = Set(ids)
        removeTabEngines { idSet.contains($0.tabID) }
    }

    /// Drops every engine (tabs, peeks, Little Arc) that used the given profile.
    func evictEngines(forProfileID id: Profile.ID) {
        if preparedPeek?.profileID == id { preparedPeek = nil }
        if preparedLittleArc?.profileID == id { preparedLittleArc = nil }
        removeTabEngines { $0.profileID == id }
        if ephemeralEngines.keys.contains(where: { $0.profileID == id }) {
            ephemeralEngines = ephemeralEngines.filter { $0.key.profileID != id }
        }
        if littleArcEngines.keys.contains(where: { $0.profileID == id }) {
            littleArcEngines = littleArcEngines.filter { $0.key.profileID != id }
        }
    }

    /// Removes tab engines whose tab/profile pair is not in the live sidebar
    /// ownership set. Nothing changes (or is notified) when all are live.
    func pruneTabEngines(retaining keys: Set<TabEngineKey>) {
        removeTabEngines { !keys.contains($0) }
    }

    /// Drops the tab engines `isStale` picks (a tab that left the sidebar, an
    /// engine of another profile than its tab's now) and says which went.
    /// Narrower than a reconcile: a tab no space shows keeps its engine.
    @discardableResult
    func dropStaleTabEngines(where isStale: (TabEngineKey) -> Bool) -> [TabEngineKey] {
        let stale = engines.keys.filter(isStale)
        removeTabEngines(where: isStale)
        return stale
    }

    /// Every engine this host holds: the tabs' (of every profile), the Peeks'
    /// and previews', the Little Darni windows', and the spares. A page in
    /// none of these, nor of a private window, a tool or an extension, is a
    /// leftover (`BrowserViewModel.closeLeftoverPages`).
    var heldEngines: [AnyObject] {
        var held: [AnyObject] = engines.values.map { $0 as AnyObject }
        held += ephemeralEngines.values.map { $0 as AnyObject }
        held += littleArcEngines.values.map { $0 as AnyObject }
        held += spareEngines.map { $0.engine as AnyObject }
        return held
    }

    func pruneLittleArcEngines(retaining keys: Set<LittleArcEngineKey>) {
        guard littleArcEngines.keys.contains(where: { !keys.contains($0) }) else { return }
        littleArcEngines = littleArcEngines.filter { keys.contains($0.key) }
    }

    func pruneEphemeralEngines(retaining keys: Set<EphemeralEngineKey>) {
        guard ephemeralEngines.keys.contains(where: { !keys.contains($0) }) else { return }
        ephemeralEngines = ephemeralEngines.filter { keys.contains($0.key) }
    }

    /// Ephemeral engine for peek overlays; discarded when the peek closes.
    func ephemeralEngine(profileID: Profile.ID) -> (id: UUID, engine: any WebEngine) {
        let id: UUID
        let engine: any WebEngine
        if let prepared = preparedPeek, prepared.profileID == profileID {
            preparedPeek = nil
            id = prepared.id
            engine = prepared.engine
        } else {
            id = UUID()
            engine = makeEngine(context: EngineProfileContext(profileID: profileID), role: .peek, shellID: id)
        }
        ephemeralEngines[EphemeralEngineKey(id: id, profileID: profileID)] = engine
        return (id, engine)
    }

    func ephemeralEngine(withID id: UUID, profileID: Profile.ID) -> (any WebEngine)? {
        ephemeralEngines[EphemeralEngineKey(id: id, profileID: profileID)]
    }

    /// Puts an engine made outside `makeEngine` in a Peek's place (tests drive a Peek's page with one).
    func adoptEphemeral(_ engine: any WebEngine, id: UUID, profileID: Profile.ID) {
        ephemeralEngines[EphemeralEngineKey(id: id, profileID: profileID)] = engine
    }

    func removeEphemeral(id: UUID, profileID: Profile.ID) {
        ephemeralEngines[EphemeralEngineKey(id: id, profileID: profileID)] = nil
    }

    /// A Peek's page becomes `tab`'s with its history and state: the engine
    /// moves out of the ephemeral set rather than a new one loading the URL.
    /// `tab.id` must be the Peek's id, which is its engine's shell identity.
    func promoteEphemeral(id: UUID, profileID: Profile.ID, to tab: Tab) -> (any WebEngine)? {
        let key = EphemeralEngineKey(id: id, profileID: profileID)
        guard tab.id == id, let engine = ephemeralEngines.removeValue(forKey: key) else { return nil }
        (engine as? EngineRoleRetagging)?.retag(as: .tab)
        adopt(engine, for: tab, profileID: profileID)
        return engine
    }

    /// A Little Darni's page becomes `tab`'s with its history and state, as a
    /// Peek's does (`promoteEphemeral`): the engine moves out of the Little
    /// Darni set rather than a new one loading the URL. `tab.id` must be the
    /// window's id, which is its engine's shell identity.
    func promoteLittleArc(id: UUID, profileID: Profile.ID, to tab: Tab) -> (any WebEngine)? {
        let key = LittleArcEngineKey(id: id, profileID: profileID)
        guard tab.id == id, let engine = littleArcEngines.removeValue(forKey: key) else { return nil }
        (engine as? EngineRoleRetagging)?.retag(as: .tab)
        adopt(engine, for: tab, profileID: profileID)
        return engine
    }

    func remove(_ id: Tab.ID) {
        removeTabEngines { $0.tabID == id }
    }

    func engine(forLittleArc id: UUID, profileID: Profile.ID) -> any WebEngine {
        let key = LittleArcEngineKey(id: id, profileID: profileID)
        if let existing = littleArcEngines[key] { return existing }
        let context = EngineProfileContext(profileID: profileID)
        let created = makeEngine(context: context, role: .littleArc, shellID: id)
        littleArcEngines[key] = created
        return created
    }

    func existingLittleArcEngine(_ id: UUID, profileID: Profile.ID) -> (any WebEngine)? {
        littleArcEngines[LittleArcEngineKey(id: id, profileID: profileID)]
    }

    /// Chromium-created contents opened by ⌥⌘-click become a Little Arc's page.
    func adoptLittleArc(_ engine: any WebEngine, id: UUID, profileID: Profile.ID) {
        let prompts = engine.pagePrompts
        prompts.role = .littleArc
        prompts.ownerTabID = nil
        prompts.profileID = profileID
        prompts.router = linkRouter
        prompts.sitePermissions = sitePermissions
        littleArcEngines[LittleArcEngineKey(id: id, profileID: profileID)] = engine
    }

    func removeLittleArc(_ id: UUID, profileID: Profile.ID) {
        littleArcEngines[LittleArcEngineKey(id: id, profileID: profileID)] = nil
    }

    func setMuted(_ muted: Bool, forTabID id: Tab.ID, profileID: Profile.ID) {
        engines[TabEngineKey(tabID: id, profileID: profileID)]?.setMuted(muted)
    }

    func pauseAllMedia() {
        for (_, engine) in engines {
            engine.pauseAllMedia()
        }
    }

    func unmuteAllTabs() {
        for (_, engine) in engines {
            engine.setMuted(false)
        }
    }

    func installBoosts(_ entries: [BoostRuntimeEntry], forTabID id: Tab.ID, profileID: Profile.ID) {
        engines[TabEngineKey(tabID: id, profileID: profileID)]?.installBoosts(entries)
    }

    func refreshBoosts(forTabID id: Tab.ID, profileID: Profile.ID) {
        engines[TabEngineKey(tabID: id, profileID: profileID)]?.refreshBoostsOnPage()
    }

    func syncBoosts(for tab: Tab, profileID: Profile.ID, entries: [BoostRuntimeEntry]) {
        let engine = engine(for: tab, profileID: profileID)
        engine.installBoosts(entries)
        if let wk = engine as? WKEngine {
            wk.onBoostPageshow = { [weak self] in
                self?.refreshBoosts(forTabID: tab.id, profileID: profileID)
            }
        }
    }
}
