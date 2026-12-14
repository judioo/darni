import Combine
import Security
import SwiftUI
import XCTest
@testable import ReArc
@testable import SidebarModel

/// A page's engine that clears what it is asked to and hands over a
/// connection, and records both; and its reloads.
final class SiteControlsTestEngine: WebEngine {
    var currentURL: URL?
    var pageTitle: String?
    var isLoading = false
    var loadProgress = 1.0
    var isCrashed = false
    var canGoBack = false
    var canGoForward = false
    var securityState = WebSecurityState.secure
    var faviconData: Data?
    var pageColor: PageColor?
    var mediaState = WebMediaState.silent
    var mediaStatePublisher: AnyPublisher<WebMediaState, Never> { Empty().eraseToAnyPublisher() }
    var linkPeekHandler: ((URL) -> Void)?
    var automaticPeekSourceURL: URL?
    var zoomFactor = 1.0
    let pagePrompts = PagePromptCenter()

    /// Each reload, with whether it ignored the cache.
    var reloads: [Bool] = []
    /// Each clear asked of the engine: what, and for which origin.
    var clears: [String] = []
    var canClear = true
    var answer: (SiteDataKind) -> SiteDataClearOutcome = { .cleared(site: "shop.example", removed: $0 == .cookies ? 3 : nil) }
    /// The tab goes here while the engine clears.
    var movesWhileClearing: URL?
    var details: SiteConnectionDetails?

    init(url: URL) { currentURL = url }

    func load(_ url: URL) { currentURL = url }
    func reload(ignoringCache: Bool) { reloads.append(ignoringCache) }
    func stopLoading() {}
    func goBack() {}
    func goForward() {}
    func setMuted(_ muted: Bool) {}
    func togglePlayPause() {}
    func skipToNextTrack() {}
    func skipToPreviousTrack() {}
    func pauseAllMedia() {}
    func setPictureInPicture(_ active: Bool) {}
    func setZoomFactor(_ factor: Double) { zoomFactor = factor }
    func makeView() -> AnyView { AnyView(EmptyView()) }
    func installBoosts(_ entries: [BoostRuntimeEntry]) {}
    func refreshBoostsOnPage() {}
    func captureSnapshot(scope: CaptureScope) async throws -> Data { Data() }
}

@MainActor
extension SiteControlsTestEngine: SiteDataClearing {
    var canClearSiteData: Bool { canClear }

    func clearSiteData(_ kind: SiteDataKind, origin: String) async -> SiteDataClearOutcome {
        clears.append("\(kind.rawValue) \(origin)")
        if let movesWhileClearing { currentURL = movesWhileClearing }
        return answer(kind)
    }
}

@MainActor
extension SiteControlsTestEngine: ConnectionDetailsProviding {
    func connectionDetails() -> SiteConnectionDetails? { details }
}

/// The site controls' ⋯ menu, its two clears and the Secure button (the
/// owner's report of 2026-12-07): Arc's seven rows, each doing its own thing;
/// Clear Cache and Clear Cookies for the one site, with a toast that says
/// what was cleared; and the connection with its certificate in the panel.
@MainActor
final class SiteControlsMenuShellTests: XCTestCase {
    /// A throwaway chain made for this test (`openssl`, 2026-12-07; its keys were not kept):
    /// `secure.example`, issued by "Darni Test Authority", until 2036-12-04 07:00:27 UTC.
    static let leaf = Data(base64Encoded: "MIIBezCCASKgAwIBAgIUcJ+oyHN8SnkCosrYa1SZa/9Vyx8wCgYIKoZIzj0EAwIwOTEdMBsGA1UECgwURGFybmkgVGVzdCBBdXRob3JpdHkxGDAWBgNVBAMMD0Rhcm5pIFRlc3QgUm9vdDAeFw0yNjEyMDcwNzAwMjdaFw0zNjEyMDQwNzAwMjdaMBkxFzAVBgNVBAMMDnNlY3VyZS5leGFtcGxlMFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAE4q4dC8/xpnd3Gg5SrnyEGYAelx5klUsvKylrXt1CF2cCxhtxe13Q+ad/cIn8tLFdCN3SWnxkAy/H2rgGjv745qMoMCYwGQYDVR0RBBIwEIIOc2VjdXJlLmV4YW1wbGUwCQYDVR0TBAIwADAKBggqhkjOPQQDAgNHADBEAiBQ/J/v8tMLs4WD2BcVOWHcn+uZ6TWa9OV9Chi6/taargIgIuItSse2HTWUb2cxAVJO7S3b+H2o2rXOMX+6gzPCcfo=")!
    static let root = Data(base64Encoded: "MIIBpzCCAUygAwIBAgIUF00Cj0Nh9lZ4hDU2HLIUs82+guUwCgYIKoZIzj0EAwIwOTEdMBsGA1UECgwURGFybmkgVGVzdCBBdXRob3JpdHkxGDAWBgNVBAMMD0Rhcm5pIFRlc3QgUm9vdDAeFw0yNjEyMDcwNzAwMjdaFw00NjEyMDIwNzAwMjdaMDkxHTAbBgNVBAoMFERhcm5pIFRlc3QgQXV0aG9yaXR5MRgwFgYDVQQDDA9EYXJuaSBUZXN0IFJvb3QwWTATBgcqhkjOPQIBBggqhkjOPQMBBwNCAASTboFPFAK2nmzxsrJOWjkX6N1l8p2vrOUVgYp2BsnpTe+MQcL9yrOBI4WA2gaZ2aAVg4hzQJKaRwOzBJF1SmGYozIwMDAdBgNVHQ4EFgQU25ABGuKHydOG24HlqKAmpq+dzk8wDwYDVR0TAQH/BAUwAwEB/zAKBggqhkjOPQQDAgNJADBGAiEAxk5/Qm2M4xZlzd4MchqmsQceQi1WEI2P3YadhqrnwusCIQD1bGzbARq5UbQPgJZKdjE1D+mcgxdYvr5EsaHy/a31cQ==")!

    private let url = URL(string: "https://www.shop.example/basket")!
    private var site: SiteControlCenter.Site { SiteControlCenter.site(for: url)! }

    private func makeModel() -> BrowserViewModel {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("rearc-site-menu-\(UUID().uuidString)")
        let model = BrowserViewModel(
            store: store,
            persistence: SidebarFilePersistence(fileURL: directory.appendingPathComponent("sidebar.json")),
            syncEngine: LocalSyncEngine(),
            faviconStore: FaviconStore(directory: nil)
        )
        model.tabUnloadDefaults = UserDefaults(suiteName: "rearc-site-menu-\(UUID().uuidString)")!
        model.externalLinkDefaults = UserDefaults(suiteName: "rearc-site-menu-links-\(UUID().uuidString)")!
        model.engineHost.makeEngineForTesting = { _, _, _, _ in SiteControlsTestEngine(url: URL(string: "about:blank")!) }
        model.engineHost.navigationSchemesForTesting = NavigationURLPolicy.EngineSchemes.chromium.union([.dailyWebUI, .creditsWebUI])
        return model
    }

    /// The model with the page's tab selected, and that page's engine.
    private func page(_ model: BrowserViewModel) -> SiteControlsTestEngine {
        let tab = model.store.addTab(kind: .today, title: "Shop", url: url)
        model.store.selectTab(tab.id)
        return SiteControlsTestEngine(url: url)
    }

    // MARK: The menu

    func testTheMenuIsArcsForAPageWhereEverythingCanRun() {
        let model = makeModel()
        let engine = page(model)
        model.extensions.isAvailable = true
        let menu = model.siteControlsMenu(for: engine, site: site)
        XCTAssertEqual(menu.map { $0.map(\.item.title) }, [
            ["Clear Cache", "Clear Cookies"],
            ["Manage Boosts…", "New Boost…"],
            ["Manage Extensions…", "Add Extension…"],
            ["All Site Settings…"],
        ])
        XCTAssertTrue(menu.joined().allSatisfy(\.isEnabled))
    }

    func testRowsThatCannotRunHereAreListedOff() {
        let model = makeModel()
        let engine = page(model)
        engine.canClear = false
        model.extensions.isAvailable = false
        model.engineHost.navigationSchemesForTesting = []
        var off = Set(model.siteControlsMenu(for: engine, site: site).joined().filter { !$0.isEnabled }.map(\.item))
        XCTAssertEqual(off, [.clearCache, .clearCookies, .manageExtensions, .addExtension, .allSiteSettings])

        // An engine that is not one that clears at all (a test engine, an engine before the call).
        let plain = PlainEngine(url: url)
        off = Set(model.siteControlsMenu(for: plain, site: site).joined().filter { !$0.isEnabled }.map(\.item))
        XCTAssertTrue(off.isSuperset(of: [.clearCache, .clearCookies]))

        // A page boosts cannot change: New Boost… is off, Manage Boosts… is not.
        let store = URL(string: "https://chromewebstore.google.com/detail/x")!
        let storeEngine = SiteControlsTestEngine(url: store)
        let storeMenu = model.siteControlsMenu(for: storeEngine, site: SiteControlCenter.site(for: store)!).joined()
        XCTAssertEqual(storeMenu.first { $0.item == .newBoost }?.isEnabled, BoostScopeMatcher.urlIsEligibleForBoosts(store))
        XCTAssertEqual(storeMenu.first { $0.item == .manageBoosts }?.isEnabled, true)
    }

    /// The owner: "almost everything … opens the same page". Each row now ends somewhere of its own.
    func testEachRowDoesItsOwnThing() async throws {
        var ends: [SiteControlCenter.MenuItem: String] = [:]
        for item in SiteControlCenter.MenuItem.allCases {
            let model = makeModel()
            let engine = page(model)
            model.extensions.isAvailable = true
            let tabsBefore = model.store.displayTabs().count
            model.performSiteControlsMenuItem(item, engine: engine, site: site)
            // The two clears run on the main actor's next turns.
            for _ in 0..<50 where item.siteDataKind != nil && model.toast == nil { await Task.yield() }
            let selected = model.store.selectedTab?.url.absoluteString ?? ""
            switch item {
            case .clearCache:
                XCTAssertEqual(engine.clears, ["cache https://www.shop.example"])
                ends[item] = "cleared " + engine.clears.joined()
            case .clearCookies:
                XCTAssertEqual(engine.clears, ["cookies https://www.shop.example"])
                ends[item] = "cleared " + engine.clears.joined()
            case .manageBoosts:
                XCTAssertTrue(model.isBoostLibraryPresented, "the Boosts library")
                XCTAssertTrue(model.store.boostsMatchingPage(url).isEmpty, "and no boost is made")
                ends[item] = "library"
            case .newBoost:
                XCTAssertEqual(model.store.boostsMatchingPage(url).count, 1, "a boost for this page, in the editor")
                XCTAssertFalse(model.isBoostLibraryPresented)
                ends[item] = "new boost"
            case .manageExtensions:
                XCTAssertEqual(selected, "chrome://extensions/")
                ends[item] = selected
            case .addExtension:
                XCTAssertEqual(selected, ExtensionsController.webStoreURL.absoluteString)
                ends[item] = selected
            case .allSiteSettings:
                XCTAssertEqual(selected, "chrome://settings/content", "the general site settings, not this site's page")
                ends[item] = selected
            }
            if item.siteDataKind != nil || item == .manageBoosts || item == .newBoost {
                XCTAssertEqual(model.store.displayTabs().count, tabsBefore, "\(item.title) opens no tab")
                XCTAssertEqual(model.store.selectedTab?.url, url)
            } else {
                XCTAssertEqual(model.store.displayTabs().count, tabsBefore + 1, "\(item.title) opens its page in a tab")
                XCTAssertTrue(engine.clears.isEmpty)
            }
            XCTAssertFalse(selected.contains("siteDetails"), "\(item.title) does not open the one site's settings page")
        }
        XCTAssertEqual(Set(ends.values).count, SiteControlCenter.MenuItem.allCases.count, "no two rows end in the same place: \(ends)")
    }

    func testTheMenuIsADarniMenuInArcsOrderAndEveryRowClosesThePanel() async {
        let model = makeModel()
        let engine = page(model)
        engine.canClear = false
        model.extensions.isAvailable = true
        var dismissed = 0
        let items = SiteControlsMoreMenu.items(model: model, engine: engine, site: site) { dismissed += 1 }
        XCTAssertEqual(items.map { $0.isSeparator ? "—" : $0.title }, [
            "Clear Cache", "Clear Cookies", "—",
            "Manage Boosts…", "New Boost…", "—",
            "Manage Extensions…", "Add Extension…", "—",
            "All Site Settings…",
        ])
        XCTAssertEqual(items.filter { !$0.isSeparator && !$0.canPick }.map(\.title), ["Clear Cache", "Clear Cookies"], "off, not gone")
        XCTAssertEqual(items[0].help, SiteControlCenter.cannotClearSiteDataHelp)
        XCTAssertNil(items[3].help)
        XCTAssertTrue(items.allSatisfy { !$0.isChecked && $0.shortcut == nil })

        items[3].action()
        XCTAssertEqual(dismissed, 1)
        XCTAssertTrue(model.isBoostLibraryPresented, "the row ran its own command")
        items[9].action()
        XCTAssertEqual(dismissed, 2)
        XCTAssertEqual(model.store.selectedTab?.url.absoluteString, "chrome://settings/content")
    }

    // MARK: Clear Cache, Clear Cookies

    func testClearCacheClearsTheCacheOnlySaysSoAndReloadsPastTheCache() async {
        let model = makeModel()
        let engine = page(model)
        let outcome = await model.clearSiteData(.cache, of: engine, site: site)
        XCTAssertEqual(outcome, .cleared(site: "shop.example", removed: nil))
        XCTAssertEqual(engine.clears, ["cache https://www.shop.example"], "one clear, of the cache, for the site the panel showed")
        XCTAssertEqual(model.toast?.message, "Cleared cached images and files for shop.example")
        XCTAssertEqual(engine.reloads, [true], "reloaded without what the page still held")
    }

    func testClearCookiesClearsCookiesOnlySaysHowManyAndReloads() async {
        let model = makeModel()
        let engine = page(model)
        let outcome = await model.clearSiteData(.cookies, of: engine, site: site)
        XCTAssertEqual(outcome, .cleared(site: "shop.example", removed: 3))
        XCTAssertEqual(engine.clears, ["cookies https://www.shop.example"])
        XCTAssertEqual(model.toast?.message, "Cleared 3 cookies for shop.example. You may need to sign in again.")
        XCTAssertEqual(engine.reloads, [false], "a plain reload: the cache was not asked to go")
    }

    func testClearingTouchesNothingOfDarnisOwn() async {
        let model = makeModel()
        let engine = page(model)
        model.visitHistory.recordVisit(url: url, title: "Shop", at: Date())
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let before = try? encoder.encode(model.store.makeSnapshot())
        let history = model.visitHistory.records
        XCTAssertFalse(history.isEmpty)
        await model.clearSiteData(.cookies, of: engine, site: site)
        await model.clearSiteData(.cache, of: engine, site: site)
        XCTAssertEqual(try? encoder.encode(model.store.makeSnapshot()), before, "tabs, the Archive and every setting are as they were")
        XCTAssertEqual(model.visitHistory.records, history, "Darni's history of the site is kept")
    }

    func testATabThatWentToAnotherSiteHasNothingClearedAndIsNotReloaded() async {
        let model = makeModel()
        let engine = page(model)
        engine.currentURL = URL(string: "https://bank.example/login")
        for kind in SiteDataKind.allCases {
            let outcome = await model.clearSiteData(kind, of: engine, site: site)
            XCTAssertEqual(outcome, .pageChanged)
        }
        XCTAssertEqual(engine.clears, [], "the engine is not even asked: the click was for the site the panel showed")
        XCTAssertEqual(engine.reloads, [])
        XCTAssertEqual(model.toast?.message, "The page changed before its cookies were cleared. Nothing was cleared.")

        // Another page of the same site is still the site.
        engine.currentURL = URL(string: "https://www.shop.example/checkout")
        let outcome = await model.clearSiteData(.cookies, of: engine, site: site)
        XCTAssertEqual(outcome, .cleared(site: "shop.example", removed: 3))
        // Another host under the same name is another origin: the panel was not drawn for it.
        engine.clears = []
        engine.currentURL = URL(string: "https://pay.shop.example/")
        let other = await model.clearSiteData(.cookies, of: engine, site: site)
        XCTAssertEqual(other, .pageChanged)
        XCTAssertEqual(engine.clears, [])
    }

    func testTheEnginesOwnNoIsSaidAndNothingIsReloaded() async {
        let model = makeModel()
        let engine = page(model)
        engine.answer = { _ in .pageChanged }
        var outcome = await model.clearSiteData(.cache, of: engine, site: site)
        XCTAssertEqual(outcome, .pageChanged)
        XCTAssertEqual(model.toast?.message, "The page changed before its cache was cleared. Nothing was cleared.")
        engine.answer = { _ in .failed }
        outcome = await model.clearSiteData(.cookies, of: engine, site: site)
        XCTAssertEqual(outcome, .failed)
        XCTAssertEqual(model.toast?.message, "Could not clear cookies for shop.example")
        XCTAssertEqual(engine.reloads, [])
    }

    func testATabThatLeftWhileTheEngineClearedIsNotReloaded() async {
        let model = makeModel()
        let engine = page(model)
        engine.movesWhileClearing = URL(string: "https://elsewhere.example/")
        let outcome = await model.clearSiteData(.cookies, of: engine, site: site)
        XCTAssertEqual(outcome, .cleared(site: "shop.example", removed: 3), "it was cleared, and the toast says so")
        XCTAssertEqual(model.toast?.message, "Cleared 3 cookies for shop.example. You may need to sign in again.")
        XCTAssertEqual(engine.reloads, [], "the page now shown is another site's: it is left alone")
    }

    func testAnEngineThatCannotClearClearsNothing() async {
        let model = makeModel()
        let engine = page(model)
        engine.canClear = false
        var outcome = await model.clearSiteData(.cache, of: engine, site: site)
        XCTAssertEqual(outcome, .failed)
        XCTAssertEqual(engine.clears, [])
        XCTAssertEqual(model.toast?.message, "Could not clear the cache for shop.example")
        outcome = await model.clearSiteData(.cookies, of: PlainEngine(url: url), site: site)
        XCTAssertEqual(outcome, .failed)
    }

    // MARK: A release's engine clears

    /// Clear Cache and Clear Cookies are on or off by the engine alone: no build
    /// number, setting or flag is asked (owner's report, 2026-12-14: both greyed
    /// out on 2501, whose engine was ABI 1.82).
    func testTheTwoClearRowsFollowTheEngineAndNothingElse() throws {
        let model = makeModel()
        let engine = page(model)
        for canClear in [true, false] {
            engine.canClear = canClear
            let clears = model.siteControlsMenu(for: engine, site: site)[0]
            XCTAssertEqual(clears.map(\.item), [.clearCache, .clearCookies])
            XCTAssertEqual(clears.map(\.isEnabled), [canClear, canClear])
        }
        XCTAssertTrue(try DarniMenuTesting.code("ReArc/BrowserViewModel+SiteData.swift")
            .contains("clearsSiteData: (engine as? SiteDataClearing)?.canClearSiteData ?? false"))
        // The Chromium engine's answer is the channel's: the feature advertised and both calls found.
        let chromium = try DarniMenuTesting.code("ReArc/Chromium/ChromiumSiteData.swift")
        XCTAssertTrue(chromium.contains("var canClearSiteData: Bool { ChromiumSiteDataChannel.isUsable }"))
        XCTAssertTrue(chromium.contains("guard runtime.capabilities.siteData, let calls = ChromiumSiteDataCalls.resolve() else"))
        XCTAssertTrue(chromium.contains(#"static let symbols = ["ReArcTabClearSiteData", "ReArcTabGetConnectionInfo"]"#))
    }

    /// A gap a release must not have fails a release verification run, and only that run.
    func testAReleaseVerificationRunFailsOnAGapItMustNotHave() {
        let key = EngineLaunchOptions.releaseVerificationEnvironmentKey
        let gap = SiteDataReleaseRule.gap(missingSymbols: [])
        XCTAssertEqual(ABIGap.outcome(gap, requiredOnRelease: true, environment: [key: "1"]),
                       .fail("a release engine must not have this gap: \(gap)"))
        for environment in [[:], [key: "0"], [key: ""], ["REARC_SELFTEST": "1"]] {
            XCTAssertEqual(ABIGap.outcome(gap, requiredOnRelease: true, environment: environment), .log("ABI-GAP \(gap)"), "\(environment)")
            XCTAssertFalse(EngineLaunchOptions.isReleaseVerificationRun(environment: environment), "\(environment)")
        }
        XCTAssertTrue(EngineLaunchOptions.isReleaseVerificationRun(environment: [key: "1"]))
        // Every other gap is a line in the log on any run, a release's too.
        XCTAssertEqual(ABIGap.outcome("favicon not advertised", requiredOnRelease: false, environment: [key: "1"]),
                       .log("ABI-GAP favicon not advertised"))
    }

    /// The rule's minor is the capabilities table's, written once.
    func testTheSiteDataGapNamesTheMinorFromTheCapabilitiesTable() throws {
        XCTAssertEqual(SiteDataReleaseRule.firstABIMinor, 83)
        XCTAssertEqual(SiteDataReleaseRule.firstABIMinor, ChromiumCapabilities.introducedIn[ChromiumCapabilities.siteDataFeature])
        XCTAssertEqual(SiteDataReleaseRule.gap(missingSymbols: []),
                       "site_data not advertised (ABI 1.83): Clear Cache and Clear Cookies are listed off, and Secure shows no certificate")
        XCTAssertEqual(SiteDataReleaseRule.gap(missingSymbols: ["ReArcTabClearSiteData"]),
                       "site_data not advertised (missing ReArcTabClearSiteData) (ABI 1.83): Clear Cache and Clear Cookies are listed off, and Secure shows no certificate")
        let rule = try DarniMenuTesting.code("ReArc/BrowserViewModel+SiteData.swift")
        XCTAssertTrue(rule.contains("ChromiumCapabilities.introducedIn[ChromiumCapabilities.siteDataFeature]"))
        XCTAssertFalse(rule.contains("= 83"), "the minor is not written a second time")
    }

    /// The release variable is read in one place: what a bundle may do with it and what a
    /// release engine must have both ask `isReleaseVerificationRun`.
    func testTheReleaseVerificationVariableIsReadInOnePlace() throws {
        let root = DarniMenuTesting.sources.appendingPathComponent("ReArc")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        var readers: [String] = []
        for url in files {
            let path = String(url.path.dropFirst(root.path.count + 1))
            let code = try DarniMenuTesting.code("ReArc/" + path)
            if code.range(of: #"\[(EngineLaunchOptions\.)?releaseVerificationEnvironmentKey\]"#, options: .regularExpression) != nil { readers.append(path) }
        }
        XCTAssertEqual(readers, ["Engine/EngineLaunchOptions.swift"])
        let options = try DarniMenuTesting.code("ReArc/Engine/EngineLaunchOptions.swift")
        XCTAssertTrue(options.contains("ShippedBuild.isVerificationBundle(infoDictionary: infoDictionary) && isReleaseVerificationRun(environment: environment)"))
    }

    /// The self-test is not compiled by `swift test` (REARC_CHROMIUM), so its step is read:
    /// on an engine that cannot clear it asks the rule and fails before it would log the gap
    /// and go on. release.sh starts the self-test as a release verification run.
    func testTheSelfTestFailsAReleaseRunOnAnEngineThatCannotClear() throws {
        let code = try DarniMenuTesting.code("ReArc/Chromium/ChromiumSelfTest.swift")
        let start = try XCTUnwrap(code.range(of: "private func siteDataChecks("))
        let end = try XCTUnwrap(code.range(of: #"let cookie = "darni_selftest_clear""#, range: start.upperBound ..< code.endIndex))
        let step = String(code[start.lowerBound ..< end.lowerBound])
        let unusable = try XCTUnwrap(step.range(of: "guard ChromiumSiteDataChannel.isUsable else {"))
        let reports = try XCTUnwrap(step.range(of: "return try abiGap(SiteDataReleaseRule.gap(missingSymbols: ChromiumSiteDataCalls.missingSymbols), requiredOnRelease: true)"))
        XCTAssertTrue(unusable.lowerBound < reports.lowerBound, "the step ends at the gap, as one a release must not have")

        // The helper: a gap that is required on a release throws what `ABIGap` decided, and every gap line goes through it.
        let helper = try XCTUnwrap(code.range(of: "private func abiGap(_ text: String, requiredOnRelease: Bool) throws {"))
        let body = String(code[helper.upperBound...].prefix(400))
        XCTAssertTrue(body.contains("switch ABIGap.outcome(text, requiredOnRelease: requiredOnRelease, environment: ProcessInfo.processInfo.environment) {"))
        XCTAssertTrue(body.contains("case .fail(let why): throw Failure(description: why)"))
        XCTAssertTrue(body.contains("case .log(let line): log(line)"))
        XCTAssertTrue(code.contains("private func abiGap(_ text: String) {\n        log(ABIGap.prefix + text)"))
        XCTAssertFalse(code.contains("log(\"ABI-GAP "), "every gap line is written through abiGap")
        XCTAssertGreaterThan(code.components(separatedBy: "abiGap(\"").count, 50)

        let release = try String(contentsOf: DarniMenuTesting.sources.deletingLastPathComponent().appendingPathComponent("scripts/release.sh"), encoding: .utf8)
        let started = try XCTUnwrap(release.range(of: #"start=\(env [^\n]*REARC_RELEASE_VERIFICATION=1[^)]*--rearc-selftest "#, options: .regularExpression),
                                    "release.sh's self-test is a release verification run")
        XCTAssertFalse(release[started].contains("--rearc-launch-probe"))
    }

    // MARK: The Secure button

    func testSecureShowsTheConnectionAndTheCertificateTheEngineHandedOver() throws {
        let model = makeModel()
        let engine = page(model)
        engine.details = SiteConnectionDetails(origin: site.origin, certificates: [Self.leaf, Self.root], protocolName: "TLS 1.3")
        XCTAssertEqual(model.siteControlsFooter(for: engine), .init(title: "Secure", symbol: "lock.fill", isWarning: false))
        let info = model.siteConnectionInfo(for: engine, site: site)
        XCTAssertEqual(info.title, "Connection is secure")
        XCTAssertTrue(info.detail.contains("shop.example"))
        XCTAssertTrue(info.hasCertificate)
        XCTAssertEqual(info.lines.map(\.label), ["Issued to", "Issued by", "Expires", "Protocol"])
        XCTAssertEqual(info.lines[0].value, "secure.example")
        XCTAssertEqual(info.lines[1].value, "Darni Test Authority")
        XCTAssertEqual(info.lines[3].value, "TLS 1.3")
        XCTAssertFalse(info.lines[2].isWarning)

        engine.securityState = .insecure
        engine.details = SiteConnectionDetails(origin: site.origin)
        let plain = model.siteConnectionInfo(for: engine, site: site)
        XCTAssertEqual(plain.title, "Connection is not secure")
        XCTAssertFalse(plain.hasCertificate)
        XCTAssertEqual(plain.lines, [])
        XCTAssertEqual(model.siteControlsFooter(for: engine).title, "Not Secure")
    }

    /// Security C2: the engine said the certificate is at fault; the security state still says
    /// secure (a page past the warning). Darni never says Secure: not the footer, not the address
    /// badge, not the details, which say why above Show Certificate….
    func testAPagePastACertificateWarningIsNeverCalledSecure() throws {
        let model = makeModel()
        let engine = page(model)
        engine.securityState = .secure
        engine.details = SiteConnectionDetails(origin: site.origin, certificates: [Self.leaf, Self.root],
                                               protocolName: "TLS 1.3", hasCertificateError: true)
        XCTAssertEqual(model.siteConnection(of: engine), .dangerous)
        let footer = model.siteControlsFooter(for: engine)
        XCTAssertEqual(footer.title, "Dangerous")
        XCTAssertTrue(footer.isWarning)
        let badge = model.siteInfoBadge(for: engine, site: site)
        XCTAssertTrue(badge.isWarning)
        XCTAssertFalse(badge.help.localizedCaseInsensitiveContains("secure"), badge.help)
        let info = model.siteConnectionInfo(for: engine, site: site)
        XCTAssertEqual(info.title, "This site is not safe")
        XCTAssertEqual(info.certificateWarning, SiteControlCenter.certificateErrorWarning)
        XCTAssertTrue(info.hasCertificate)

        // The same page without the error reads secure again: the rule is the error, not the page.
        engine.details?.hasCertificateError = false
        XCTAssertEqual(model.siteControlsFooter(for: engine).title, "Secure")
        XCTAssertNil(model.siteConnectionInfo(for: engine, site: site).certificateWarning)
    }

    func testACertificateOfAnotherSiteOrOfNoEngineIsNotShown() {
        let model = makeModel()
        let engine = page(model)
        // The engine's page is another site's by now: its certificate is not this panel's.
        engine.details = SiteConnectionDetails(origin: "https://bank.example", certificates: [Self.leaf], protocolName: "TLS 1.3")
        XCTAssertNil(model.siteConnectionDetails(for: engine, site: site))
        let info = model.siteConnectionInfo(for: engine, site: site)
        XCTAssertFalse(info.hasCertificate)
        XCTAssertEqual(info.lines, [])
        XCTAssertEqual(info.title, "Connection is secure", "the connection's own words still show")
        XCTAssertFalse(model.showSiteCertificate(for: engine, site: site, in: nil))

        // An engine that hands nothing over (a Chromium engine before the call).
        XCTAssertFalse(model.siteConnectionInfo(for: PlainEngine(url: url), site: site).hasCertificate)
        // Bytes that are no certificate: nothing is shown of them.
        engine.details = SiteConnectionDetails(origin: site.origin, certificates: [Data([1, 2, 3])])
        XCTAssertFalse(model.siteConnectionInfo(for: engine, site: site).hasCertificate)
        XCTAssertFalse(model.showSiteCertificate(for: engine, site: site, in: nil))
    }

    func testShowCertificateHandsTheWholeChainToTheViewerAndNeverTheSettingsPage() throws {
        let model = makeModel()
        let engine = page(model)
        engine.details = SiteConnectionDetails(origin: site.origin, certificates: [Self.leaf, Self.root])
        var shown: [SecTrust] = []
        model.presentCertificate = { trust, _ in shown.append(trust) }
        let tabs = model.store.displayTabs().count
        XCTAssertTrue(model.showSiteCertificate(for: engine, site: site, in: nil))
        XCTAssertEqual(shown.count, 1)
        XCTAssertEqual(SiteCertificate.chain(of: try XCTUnwrap(shown.first)), [Self.leaf, Self.root], "the engine's chain, the site's own first")
        XCTAssertEqual(model.store.displayTabs().count, tabs, "no settings tab")
        XCTAssertEqual(model.store.selectedTab?.url, url)
    }

    /// The viewer seam is the model's own (consistency, 2026-12-07): one model's stand-in never
    /// reaches another model, so a test's never reaches the next test.
    func testTheCertificateViewerSeamIsEachModelsOwn() {
        let first = makeModel(), second = makeModel()
        var shownByFirst = 0
        first.presentCertificate = { _, _ in shownByFirst += 1 }
        let engine = page(second)
        engine.details = SiteConnectionDetails(origin: site.origin, certificates: [Self.leaf, Self.root])
        var shownBySecond = 0
        second.presentCertificate = { _, _ in shownBySecond += 1 }
        XCTAssertTrue(second.showSiteCertificate(for: engine, site: site, in: nil))
        XCTAssertEqual(shownBySecond, 1)
        XCTAssertEqual(shownByFirst, 0, "the other model's viewer was used")
    }

    func testACertificateIsReadForWhoWhomAndUntilWhen() throws {
        let summary = try XCTUnwrap(SiteCertificate.summary(der: Self.leaf))
        XCTAssertEqual(summary.subject, "secure.example")
        XCTAssertEqual(summary.issuer, "Darni Test Authority", "the organisation, before the issuing certificate's own name")
        XCTAssertEqual(try XCTUnwrap(summary.expires).timeIntervalSince1970, 2_111_986_827, accuracy: 1)
        let root = try XCTUnwrap(SiteCertificate.summary(der: Self.root))
        XCTAssertEqual(root.issuer, "Darni Test Authority")
        XCTAssertNil(SiteCertificate.summary(der: Data([0x30, 0x00])))
        XCTAssertNil(SiteCertificate.certificates([Self.leaf, Data([9])]), "half a chain is not a chain")
        XCTAssertNil(SiteCertificate.certificates([]))
        XCTAssertNil(SiteCertificate.trust(for: [], host: "secure.example"))
        XCTAssertNotNil(SiteCertificate.trust(for: [Self.leaf, Self.root], host: "secure.example"))
    }

    // MARK: The rows' look and menus

    func testASwitchRowsDiscIsFilledWhileItIsOnAndOnlyThen() {
        let on = SiteControlsSettingRowView.discColor(isOn: true, isDark: false)
        XCTAssertEqual(on, SiteControlsPinBadge.fill, "the panel's own blue")
        XCTAssertEqual(SiteControlsSettingRowView.discColor(isOn: true, isDark: true), SiteControlsPinBadge.fill)
        for isDark in [false, true] {
            let off = SiteControlsSettingRowView.discColor(isOn: false, isDark: isDark)
            XCTAssertNotEqual(off, on)
            XCTAssertEqual(off, SiteControlsSettingRowView.discColor(isOn: nil, isDark: isDark), "off is the look every other row has")
        }
    }

    func testARowWithSeveralActionsOpensADarniMenuOfThem() {
        let row = SiteControlCenter.settingRows(permissions: [], permissionsInEngine: false, autoPiP: .enabled, autoPiPEnabled: true)[0]
        XCTAssertEqual(row.actions, [.block, .snoozeOneHour])
        var performed: [SiteControlCenter.SettingAction] = []
        let items = SiteControlsSettingRowView.menuItems(for: row) { performed.append($0) }
        XCTAssertEqual(items.map(\.title), ["Block", "Snooze for 1 Hour"])
        XCTAssertTrue(items.allSatisfy(\.canPick))
        items[1].action()
        XCTAssertEqual(performed, [.snoozeOneHour])
    }
}
