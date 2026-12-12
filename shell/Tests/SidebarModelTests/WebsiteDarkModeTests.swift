import XCTest
@testable import SidebarModel

/// Dark mode for websites: how the setting, Darni's appearance and a site's
/// own choice decide a page, what is kept and where, what the site controls
/// row says, and what the engine is told (engine patch tab/105, ABI 1.73).
final class WebsiteDarkModeTests: XCTestCase {
    private let profile = UUID()
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("rearc-dark-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: directory) }

    private func defaults() -> UserDefaults { UserDefaults(suiteName: "rearc-dark-\(UUID().uuidString)")! }

    // MARK: The setting

    func testTheSettingIsOffUntilItIsChosenAndAnUnknownValueReadsAsOff() {
        let defaults = defaults()
        XCTAssertEqual(WebsiteDarkModeSetting.load(from: defaults), .off, "an install that never saw the setting")
        XCTAssertNil(defaults.object(forKey: WebsiteDarkModeSetting.defaultsKey), "reading writes nothing")
        for setting in WebsiteDarkModeSetting.allCases {
            setting.save(to: defaults)
            XCTAssertEqual(WebsiteDarkModeSetting.load(from: defaults), setting)
        }
        defaults.set("sepia", forKey: WebsiteDarkModeSetting.defaultsKey)
        XCTAssertEqual(WebsiteDarkModeSetting.load(from: defaults), .off, "a later build's value")
        defaults.set(true, forKey: WebsiteDarkModeSetting.defaultsKey)
        XCTAssertEqual(WebsiteDarkModeSetting.load(from: defaults), .off, "not a string")
        XCTAssertEqual(WebsiteDarkModeSetting.defaultsKey, "rearc.websiteDarkMode")
        XCTAssertEqual(WebsiteDarkModeSetting.allCases.map(\.title), ["Off (default)", "When Darni is dark", "Always"])
    }

    func testTheSettingWithDarnisAppearance() {
        XCTAssertFalse(WebsiteDarkModeSetting.off.isDark(appIsDark: false))
        XCTAssertFalse(WebsiteDarkModeSetting.off.isDark(appIsDark: true), "Off is off whatever the Mac looks like")
        XCTAssertFalse(WebsiteDarkModeSetting.followAppearance.isDark(appIsDark: false))
        XCTAssertTrue(WebsiteDarkModeSetting.followAppearance.isDark(appIsDark: true))
        XCTAssertTrue(WebsiteDarkModeSetting.always.isDark(appIsDark: false))
        XCTAssertTrue(WebsiteDarkModeSetting.always.isDark(appIsDark: true))
    }

    func testASitesOwnChoiceWinsOverTheSettingAndTheAppearance() {
        for setting in WebsiteDarkModeSetting.allCases {
            for appIsDark in [false, true] {
                XCTAssertTrue(WebsiteDarkMode.isDark(setting: setting, appIsDark: appIsDark, choice: .on), "\(setting) \(appIsDark)")
                XCTAssertFalse(WebsiteDarkMode.isDark(setting: setting, appIsDark: appIsDark, choice: .off), "\(setting) \(appIsDark)")
                XCTAssertEqual(WebsiteDarkMode.isDark(setting: setting, appIsDark: appIsDark, choice: nil),
                               setting.isDark(appIsDark: appIsDark), "no choice follows the setting")
            }
        }
    }

    // MARK: The sites

    func testASiteIsThePagesHostWholeAndOnlyAWebsiteHasOne() {
        func host(_ text: String) -> String? { WebsiteDarkModeSites.host(for: URL(string: text)) }
        XCTAssertEqual(host("https://www.Example.com/a?b#c"), "example.com", "lower case, without www.: one meaning of this site (SiteKey)")
        XCTAssertEqual(host("http://example.com:8080/"), "example.com", "no port")
        XCTAssertEqual(host("https://user:secret@example.com/"), "example.com", "no credentials")
        XCTAssertEqual(host("http://127.0.0.1:9000/x"), "127.0.0.1")
        XCTAssertEqual(host("http://localhost/"), "localhost")
        XCTAssertEqual(host("http://[::1]:8000/"), "[::1]", "as a URL writes an IPv6 host")
        XCTAssertEqual(host("https://bücher.example/"), "xn--bcher-kva.example", "punycode, as the engine has it")
        XCTAssertNil(host("file:///Users/someone/page.html"))
        XCTAssertNil(host("about:blank"))
        XCTAssertNil(host("chrome://settings/"))
        XCTAssertNil(host("chrome-extension://abcdefghijklmnopabcdefghijklmnop/popup.html"))
        XCTAssertNil(host("data:text/html,hello"))
        XCTAssertNil(WebsiteDarkModeSites.host(for: nil))
        XCTAssertTrue(WebsiteDarkModeSites.isHost("a-b_c.example"))
        for bad in ["", "Example.com", "exa mple.com", "example.com/path", "https://example.com", "ex\u{e9}mple.com", String(repeating: "a", count: 254)] {
            XCTAssertFalse(WebsiteDarkModeSites.isHost(bad), bad)
        }
    }

    func testChoicesAreKeptPerProfileAndForgottenWhenSetBackToTheSetting() {
        var sites = WebsiteDarkModeSites()
        let other = UUID()
        XCTAssertTrue(sites.set(.on, forHost: "news.example", profile: profile))
        XCTAssertFalse(sites.set(.on, forHost: "news.example", profile: profile), "the same choice changes nothing")
        XCTAssertTrue(sites.set(.off, forHost: "bank.example", profile: profile))
        XCTAssertTrue(sites.set(.off, forHost: "news.example", profile: other))
        XCTAssertFalse(sites.set(.on, forHost: "Not A Host", profile: profile))
        XCTAssertEqual(sites.choice(forHost: "news.example", profile: profile), .on)
        XCTAssertEqual(sites.choice(forHost: "news.example", profile: other), .off, "another profile's own")
        XCTAssertEqual(sites.choice(forHost: "www.news.example", profile: profile), .on, "www. is the same site (SiteKey)")
        XCTAssertNil(sites.choice(forHost: "blog.news.example", profile: profile), "a subdomain is another site")
        XCTAssertEqual(sites.choices(for: profile), ["news.example": .on, "bank.example": .off])

        XCTAssertTrue(sites.set(nil, forHost: "news.example", profile: profile))
        XCTAssertFalse(sites.set(nil, forHost: "news.example", profile: profile))
        XCTAssertNil(sites.choice(forHost: "news.example", profile: profile))
        XCTAssertTrue(sites.set(nil, forHost: "bank.example", profile: profile))
        XCTAssertEqual(sites.scopes.keys.sorted(), [other.uuidString], "a profile with no site left is not named")

        XCTAssertTrue(sites.removeProfile(other))
        XCTAssertFalse(sites.removeProfile(other))
        XCTAssertTrue(sites.isEmpty)
    }

    func testAProfileTakesNoMoreSitesThanTheEngineDoes() {
        var sites = WebsiteDarkModeSites()
        for index in 0..<WebsiteDarkModeSites.maxHostsPerChoice {
            XCTAssertTrue(sites.set(.on, forHost: "s\(index).example", profile: profile))
        }
        XCTAssertFalse(sites.set(.on, forHost: "one-more.example", profile: profile))
        XCTAssertTrue(sites.set(.off, forHost: "one-more.example", profile: profile), "the other list has room")
        XCTAssertTrue(sites.set(.off, forHost: "s0.example", profile: profile), "a change of mind frees a place")
        XCTAssertTrue(sites.set(.on, forHost: "one-more.example", profile: profile))
    }

    func testProfilesThatAreGoneLoseTheirSites() {
        var sites = WebsiteDarkModeSites()
        let gone = UUID()
        sites.set(.on, forHost: "a.example", profile: profile)
        sites.set(.on, forHost: "b.example", profile: gone)
        XCTAssertTrue(sites.keepOnly(profiles: [profile]))
        XCTAssertFalse(sites.keepOnly(profiles: [profile]))
        XCTAssertEqual(sites.scopes.keys.sorted(), [profile.uuidString])
    }

    func testTheFileHoldsTheSitesByProfileAndIsRemovedWhenNoneIsLeft() throws {
        let file = directory.appendingPathComponent(WebsiteDarkModeSites.fileName)
        XCTAssertEqual(WebsiteDarkModeSites.fileName, "WebsiteDarkMode.json")
        XCTAssertTrue(WebsiteDarkModeSites.load(from: file).isEmpty, "no file: no site")
        var sites = WebsiteDarkModeSites()
        try sites.save(to: file)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "nothing to keep: no file is made")

        sites.set(.on, forHost: "news.example", profile: profile)
        sites.set(.off, forHost: "bank.example", profile: profile)
        try sites.save(to: file)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        XCTAssertEqual(json["version"] as? Int, WebsiteDarkModeSites.currentVersion)
        XCTAssertEqual(json["scopes"] as? [String: [String: String]], [profile.uuidString: ["news.example": "on", "bank.example": "off"]])
        XCTAssertEqual(WebsiteDarkModeSites.load(from: file), sites)

        sites.set(nil, forHost: "news.example", profile: profile)
        sites.set(nil, forHost: "bank.example", profile: profile)
        try sites.save(to: file)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "no site left: nothing says which sites had a choice")
    }

    func testAFileFromALaterBuildIsReadForWhatThisBuildKnows() throws {
        let file = directory.appendingPathComponent(WebsiteDarkModeSites.fileName)
        let later: [String: Any] = [
            "version": 2,
            "tint": ["news.example": "sepia"],
            "scopes": [
                profile.uuidString: ["news.example": "on", "bank.example": "off", "paper.example": "sepia", "Not A Host": "on"],
                "not-a-profile": ["x.example": "on"],
                UUID().uuidString: ["only.example": "sepia"],
            ],
        ]
        try JSONSerialization.data(withJSONObject: later).write(to: file)
        let sites = WebsiteDarkModeSites.load(from: file)
        XCTAssertEqual(sites.scopes, [profile.uuidString: ["news.example": .on, "bank.example": .off]])

        try Data("not json".utf8).write(to: file)
        XCTAssertTrue(WebsiteDarkModeSites.load(from: file).isEmpty, "an unreadable file is an empty record, never a crash")
        try Data(#"{"scopes": 7}"#.utf8).write(to: file)
        XCTAssertTrue(WebsiteDarkModeSites.load(from: file).isEmpty)
        try Data(#"[]"#.utf8).write(to: file)
        XCTAssertTrue(WebsiteDarkModeSites.load(from: file).isEmpty)
    }

    // MARK: The engine

    func testTheEngineIsToldWhetherPagesAreDarkAndWhichHostsDiffer() {
        let sites: [String: WebsiteDarkModeSiteChoice] = ["z.example": .on, "a.example": .on, "m.example": .off]
        // Each site and its www. form: the engine matches a page's host whole.
        XCTAssertEqual(WebsiteDarkMode.engineState(setting: .off, appIsDark: true, sites: sites),
                       .init(dark: false, darkHosts: ["a.example", "www.a.example", "z.example", "www.z.example"],
                             lightHosts: ["m.example", "www.m.example"]))
        XCTAssertEqual(WebsiteDarkMode.engineState(setting: .always, appIsDark: false, sites: sites),
                       .init(dark: true, darkHosts: ["a.example", "www.a.example", "z.example", "www.z.example"],
                             lightHosts: ["m.example", "www.m.example"]),
                       "a choice that says what the setting says is sent too: it holds when the setting changes")
        XCTAssertEqual(WebsiteDarkMode.engineState(setting: .followAppearance, appIsDark: true, sites: [:]), .init(dark: true))
        XCTAssertEqual(WebsiteDarkMode.engineState(setting: .followAppearance, appIsDark: false, sites: [:]), .init(dark: false))
    }

    private final class RecordingEngine: WebsiteDarkModeEngine {
        var calls: [String] = []
        func setWebsiteDarkMode(engineProfile: UInt64, state: WebsiteDarkMode.EngineState) {
            calls.append("\(engineProfile) \(state.dark ? "dark" : "light") on[\(state.darkHosts.joined(separator: ","))] off[\(state.lightHosts.joined(separator: ","))]")
        }
        func take() -> [String] {
            defer { calls = [] }
            return calls
        }
    }

    func testTheEngineHearsOfAProfileAtItsLoadAndThenOnlyOfChanges() {
        let engine = RecordingEngine()
        let other = UUID()
        var states: [UUID: WebsiteDarkMode.EngineState] = [:]
        let sync = WebsiteDarkModeEngineSync(engine: engine) { states[$0] ?? .init(dark: false) }

        sync.profileOpened(engineProfile: 0, profile: profile)
        sync.profileOpened(engineProfile: 4, profile: profile)
        XCTAssertEqual(engine.take(), [], "the state an engine starts with is not sent: an install that never uses the setting makes no call")

        states[profile] = .init(dark: true)
        sync.stateChanged()
        XCTAssertEqual(engine.take(), ["4 dark on[] off[]"])
        sync.stateChanged()
        XCTAssertEqual(engine.take(), [], "nothing changed")

        states[profile] = .init(dark: true, lightHosts: ["bank.example"])
        states[other] = .init(dark: false, darkHosts: ["news.example"])
        sync.profileOpened(engineProfile: 9, profile: other)
        XCTAssertEqual(engine.take(), ["4 dark on[] off[bank.example]", "9 light on[news.example] off[]"])

        states[profile] = .init(dark: false)
        sync.stateChanged()
        XCTAssertEqual(engine.take(), ["4 light on[] off[]"], "back to nothing is said, once")

        // The engine forgets a profile it unloads: the next load is told again.
        sync.profileClosed(engineProfile: 9)
        sync.stateChanged()
        XCTAssertEqual(engine.take(), [])
        sync.profileOpened(engineProfile: 12, profile: other)
        XCTAssertEqual(engine.take(), ["12 light on[news.example] off[]"])
    }

    // MARK: The site controls row

    private func row(_ setting: WebsiteDarkModeSetting, dark appIsDark: Bool = false, _ choice: WebsiteDarkModeSiteChoice?,
                     isPrivate: Bool = false) -> SiteControlCenter.SettingRow {
        SiteControlCenter.websiteDarkModeRow(setting: setting, appIsDark: appIsDark, choice: choice, isPrivate: isPrivate)
    }

    /// The owner, 2026-12-07: "It should be a quick click on and off button."
    func testTheRowIsASwitchWithOneActionAndNoMenu() {
        let off = row(.off, nil)
        XCTAssertEqual(off.kind, .websiteDarkMode)
        XCTAssertEqual(off.title, "Dark mode on this site")
        XCTAssertEqual(off.state, "Off")
        XCTAssertEqual(off.symbol, "moon")
        XCTAssertEqual(off.isOn, false)
        XCTAssertFalse(off.isBlocked)
        XCTAssertEqual(off.actions, [.darkModeOnForSite], "one action is a click")

        let always = row(.always, nil)
        XCTAssertEqual(always.state, "On")
        XCTAssertEqual(always.symbol, "moon.fill")
        XCTAssertEqual(always.isOn, true)
        XCTAssertEqual(always.actions, [.darkModeOffForSite])

        XCTAssertEqual(row(.followAppearance, dark: true, nil).state, "On")
        XCTAssertEqual(row(.followAppearance, dark: false, nil).state, "Off")

        // Every combination of setting, appearance and choice: one action, the one that turns
        // the site the other way, and the state is "On" or "Off" and nothing else.
        for setting in WebsiteDarkModeSetting.allCases {
            for appIsDark in [false, true] {
                for choice in [WebsiteDarkModeSiteChoice?.none, .on, .off] {
                    let row = row(setting, dark: appIsDark, choice)
                    let dark = WebsiteDarkMode.isDark(setting: setting, appIsDark: appIsDark, choice: choice)
                    XCTAssertEqual(row.isOn, dark)
                    XCTAssertEqual(row.state, dark ? "On" : "Off", "\(setting) \(appIsDark) \(String(describing: choice))")
                    XCTAssertEqual(row.actions, [dark ? .darkModeOffForSite : .darkModeOnForSite], "never a menu")
                    XCTAssertEqual(row.symbol, dark ? "moon.fill" : "moon")
                }
            }
        }

        let privateWindow = row(.always, .off, isPrivate: true)
        XCTAssertEqual(privateWindow.state, "Off", "a private window reads its profile's choice")
        XCTAssertEqual(privateWindow.isOn, false)
        XCTAssertEqual(privateWindow.actions, [], "and writes none")

        XCTAssertEqual(SiteControlCenter.SettingAction.darkModeOnForSite.title, "Turn On Dark Mode for This Site")
        XCTAssertEqual(SiteControlCenter.SettingAction.darkModeOffForSite.title, "Turn Off Dark Mode for This Site")
    }

    func testOnlyTheSwitchRowsSayWhetherTheyAreOn() {
        let blocking = SiteControlCenter.contentBlockingRow(settings: .newProfile, pageURL: URL(string: "https://news.example/"),
                                                            blockedCount: 2, listsAvailable: true, isPrivate: false)
        XCTAssertNil(blocking.isOn)
        let rows = SiteControlCenter.settingRows(permissions: [], permissionsInEngine: true, autoPiP: .enabled, autoPiPEnabled: true)
        XCTAssertTrue(rows.allSatisfy { $0.isOn == nil })
    }

    /// What a click stores: nothing where the site is turned to what the setting gives it.
    func testTheSwitchStoresAChoiceOnlyWhereTheSiteDiffersFromTheSetting() {
        func choice(_ on: Bool, _ setting: WebsiteDarkModeSetting, dark: Bool = false) -> WebsiteDarkModeSiteChoice? {
            WebsiteDarkMode.choice(turningOn: on, setting: setting, appIsDark: dark)
        }
        XCTAssertEqual(choice(true, .off), .on)
        XCTAssertNil(choice(false, .off), "off is what the setting says: the site follows it again")
        XCTAssertNil(choice(true, .always))
        XCTAssertEqual(choice(false, .always), .off)
        XCTAssertEqual(choice(true, .followAppearance, dark: false), .on)
        XCTAssertNil(choice(false, .followAppearance, dark: false))
        XCTAssertNil(choice(true, .followAppearance, dark: true))
        XCTAssertEqual(choice(false, .followAppearance, dark: true), .off)
    }

    /// The owner's report: "The wording never returns to the original." One click and one
    /// more, from every start: the row reads what it read, and the site is as it was.
    func testOnAndOffAgainLeavesTheRowReadingWhatItReadBefore() throws {
        for setting in WebsiteDarkModeSetting.allCases {
            for appIsDark in [false, true] {
                for start in [WebsiteDarkModeSiteChoice?.none, .on, .off] {
                    let before = row(setting, dark: appIsDark, start)
                    let wasDark = try XCTUnwrap(before.isOn)
                    let first = WebsiteDarkMode.choice(turningOn: !wasDark, setting: setting, appIsDark: appIsDark)
                    let middle = row(setting, dark: appIsDark, first)
                    XCTAssertEqual(middle.isOn, !wasDark, "one click turns it the other way")
                    XCTAssertNotEqual(middle.state, before.state)
                    let second = WebsiteDarkMode.choice(turningOn: wasDark, setting: setting, appIsDark: appIsDark)
                    let after = row(setting, dark: appIsDark, second)
                    XCTAssertEqual(after.state, before.state, "\(setting) \(appIsDark) \(String(describing: start))")
                    XCTAssertEqual(after.symbol, before.symbol)
                    XCTAssertEqual(after.actions, before.actions)
                    XCTAssertEqual(WebsiteDarkMode.isDark(setting: setting, appIsDark: appIsDark, choice: second), wasDark)
                }
            }
        }
        // From a site that followed the setting, the two clicks leave no choice behind.
        let on = WebsiteDarkMode.choice(turningOn: true, setting: .off, appIsDark: false)
        XCTAssertEqual(on, .on)
        XCTAssertNil(WebsiteDarkMode.choice(turningOn: false, setting: .off, appIsDark: false))
    }

    // MARK: The stored choices of builds before the switch (migration)

    /// A `WebsiteDarkMode.json` as every build from 1433 to 2458 wrote it, with the choices
    /// the old row's menu made: "On for this site", "Off for this site", and choices that say
    /// what the setting says. Nothing in it is dropped by reading, each site is dark or not as
    /// before, and the switch takes each on from there. Since one meaning of "this site"
    /// (2026-12-07) it is read as version 2, and the engine is also told each site's www. form.
    func testAFileOfChoicesFromBeforeTheSwitchIsKeptAndWorksWithIt() throws {
        let profile = UUID(uuidString: "8D3A5C0E-1B2F-4A6D-9E7C-0F1A2B3C4D5E")!
        let old = #"{"scopes":{"8D3A5C0E-1B2F-4A6D-9E7C-0F1A2B3C4D5E":{"always-off.example":"off","news.example":"on","theguardian.com":"off"}},"version":1}"#
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dark-mode-migration-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent(WebsiteDarkModeSites.fileName)
        try Data(old.utf8).write(to: file)

        var sites = WebsiteDarkModeSites.load(from: file)
        XCTAssertEqual(sites.version, WebsiteDarkModeSites.currentVersion)
        XCTAssertEqual(sites.choices(for: profile), ["always-off.example": .off, "news.example": .on, "theguardian.com": .off])

        // Saved again without a change, only the version differs: these names had no www.
        try sites.save(to: file)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), old.replacingOccurrences(of: #""version":1"#, with: #""version":2"#))

        // The engine is told what it was told before, and each site's www. form.
        XCTAssertEqual(WebsiteDarkMode.engineState(setting: .off, appIsDark: false, sites: sites.choices(for: profile)),
                       WebsiteDarkMode.EngineState(dark: false, darkHosts: ["news.example", "www.news.example"],
                                                   lightHosts: ["always-off.example", "www.always-off.example", "theguardian.com", "www.theguardian.com"]))

        // The old row said "On for this site" and "Off for this site"; the switch says On and Off.
        func state(_ host: String, _ setting: WebsiteDarkModeSetting) -> String {
            row(setting, sites.choice(forHost: host, profile: profile)).state
        }
        XCTAssertEqual(state("news.example", .off), "On")
        XCTAssertEqual(state("theguardian.com", .off), "Off", "the owner's recording ended here, at \"Off for this site\"")
        XCTAssertEqual(state("always-off.example", .always), "Off")

        // A click on each, as the view model makes it.
        func click(_ host: String, _ setting: WebsiteDarkModeSetting) {
            let dark = WebsiteDarkMode.isDark(setting: setting, appIsDark: false, choice: sites.choice(forHost: host, profile: profile))
            sites.set(WebsiteDarkMode.choice(turningOn: !dark, setting: setting, appIsDark: false), forHost: host, profile: profile)
        }
        // "On for this site" off: the old choice goes, and the site follows the setting again.
        click("news.example", .off)
        XCTAssertNil(sites.choice(forHost: "news.example", profile: profile))
        XCTAssertEqual(state("news.example", .off), "Off")
        // An old "off" that says what the setting says: one click turns the site on, one more leaves no choice.
        click("theguardian.com", .off)
        XCTAssertEqual(sites.choice(forHost: "theguardian.com", profile: profile), .on)
        XCTAssertEqual(state("theguardian.com", .off), "On")
        click("theguardian.com", .off)
        XCTAssertNil(sites.choice(forHost: "theguardian.com", profile: profile))
        XCTAssertEqual(state("theguardian.com", .off), "Off")
        // An old "off" against Always holds until it is switched on, and then follows the setting.
        click("always-off.example", .always)
        XCTAssertNil(sites.choice(forHost: "always-off.example", profile: profile))
        XCTAssertEqual(state("always-off.example", .always), "On")

        // What this build writes is the same format with version 2: an older build reads its
        // scopes whatever the version (it matches only the names without www. then).
        sites.set(.off, forHost: "www.kept.example", profile: profile)
        try sites.save(to: file)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8),
                       #"{"scopes":{"8D3A5C0E-1B2F-4A6D-9E7C-0F1A2B3C4D5E":{"kept.example":"off"}},"version":2}"#)
    }

    func testTheRowSitsUnderBlockingAndIsAbsentWithoutAnEngineThatHasIt() {
        let dark = SiteControlCenter.websiteDarkModeRow(setting: .always, appIsDark: false, choice: nil, isPrivate: false)
        let blocking = SiteControlCenter.contentBlockingRow(settings: .newProfile, pageURL: URL(string: "https://news.example/"),
                                                            blockedCount: 2, listsAvailable: true, isPrivate: false)
        func kinds(contentBlocking: SiteControlCenter.SettingRow?, websiteDarkMode: SiteControlCenter.SettingRow?) -> [SiteControlCenter.SettingRow.Kind] {
            SiteControlCenter.settingRows(contentBlocking: contentBlocking, websiteDarkMode: websiteDarkMode, permissions: [],
                                          permissionsInEngine: true, autoPiP: .enabled, autoPiPEnabled: true).map(\.kind)
        }
        XCTAssertEqual(kinds(contentBlocking: blocking, websiteDarkMode: dark), [.contentBlocking, .websiteDarkMode, .autoPictureInPicture])
        XCTAssertEqual(kinds(contentBlocking: nil, websiteDarkMode: dark), [.websiteDarkMode, .autoPictureInPicture])
        XCTAssertEqual(kinds(contentBlocking: blocking, websiteDarkMode: nil), [.contentBlocking, .autoPictureInPicture], "the panel is as it was")
    }

    // MARK: The sites and the profile's history (security DM-1)

    func testThePagesThatCanDeleteHistoryAreChromiumsSettingsAndHistory() {
        func can(_ text: String) -> Bool { WebsiteDarkModeHistory.canDeleteHistory(pageURL: URL(string: text)) }
        XCTAssertTrue(can("chrome://settings/clearBrowserData"), "Clear Browsing Data")
        XCTAssertTrue(can("chrome://settings/privacy"), "the dialog is opened from here too, without a new page")
        XCTAssertTrue(can("chrome://settings"))
        XCTAssertTrue(can("CHROME://Settings/clearBrowserData"))
        XCTAssertTrue(can("chrome://history"))
        XCTAssertTrue(can("chrome://history/?q=news"))
        XCTAssertFalse(can("chrome://extensions"))
        XCTAssertFalse(can("chrome://downloads"))
        XCTAssertFalse(can("https://settings/clearBrowserData"), "a website with that name is not the engine's page")
        XCTAssertFalse(can("https://example.com/chrome://settings"))
        XCTAssertFalse(can("about:blank"))
        XCTAssertFalse(WebsiteDarkModeHistory.canDeleteHistory(pageURL: nil))
    }

    func testAHistoryRowIsAVisitToAHostByTheRuleTheChoicesAreKeptUnder() {
        XCTAssertTrue(WebsiteDarkModeHistory.isVisit("https://news.example/story?id=1", toHost: "news.example"))
        XCTAssertTrue(WebsiteDarkModeHistory.isVisit("http://NEWS.example:8080/", toHost: "news.example"))
        XCTAssertTrue(WebsiteDarkModeHistory.isVisit("https://www.news.example/", toHost: "news.example"), "www. is the same site")
        XCTAssertFalse(WebsiteDarkModeHistory.isVisit("https://blog.news.example/", toHost: "news.example"), "a subdomain is another site")
        XCTAssertFalse(WebsiteDarkModeHistory.isVisit("https://other.example/?from=news.example", toHost: "news.example"),
                       "the host in a query is not a visit: the history's text search finds such rows too")
        XCTAssertFalse(WebsiteDarkModeHistory.isVisit("chrome://history/?q=news.example", toHost: "news.example"))
        XCTAssertFalse(WebsiteDarkModeHistory.isVisit("not a url", toHost: "news.example"))
    }

    func testASiteIsGoneOnlyWhenEveryStorageSaysItHasNoVisit() {
        let main = UUID(), container = UUID()
        var history: [UUID: [String: Bool]] = [
            main: ["a.example": true, "b.example": false, "c.example": false, "d.example": false],
            container: ["b.example": true, "c.example": false, "e.example": true],
        ]
        // The storages that cannot say for a host (a refused query).
        var cannotSay: [UUID: Set<String>] = [main: ["e.example"], container: ["d.example"]]
        var asked: [String] = []
        let ask: WebsiteDarkModeHistory.Ask = { storage, host, reply in
            asked.append("\(storage == main ? "main" : "container") \(host)")
            reply(cannotSay[storage]?.contains(host) == true ? nil : history[storage]?[host] ?? false)
        }
        var gone: [String]?
        WebsiteDarkModeHistory.hostsWithoutVisits(["a.example", "b.example", "c.example", "d.example", "e.example"],
                                                  storages: [main, container], ask: ask) { gone = $0 }
        XCTAssertEqual(gone, ["c.example"], "only the site no storage has; one that cannot say keeps the site")
        XCTAssertEqual(asked, ["main a.example", "main b.example", "container b.example", "main c.example", "container c.example",
                               "main d.example", "container d.example", "main e.example"],
                       "a container is asked only when the profile has no visit, and nothing after a yes or a cannot-say")

        history = [:]
        cannotSay = [:]
        WebsiteDarkModeHistory.hostsWithoutVisits(["a.example", "b.example"], storages: [main, container], ask: ask) { gone = $0 }
        XCTAssertEqual(gone, ["a.example", "b.example"], "all history cleared: every site goes")
        WebsiteDarkModeHistory.hostsWithoutVisits(["a.example"], storages: [], ask: ask) { gone = $0 }
        XCTAssertEqual(gone, [], "nobody to ask: nothing is dropped")
        WebsiteDarkModeHistory.hostsWithoutVisits([], storages: [main], ask: ask) { gone = $0 }
        XCTAssertEqual(gone, [])
    }

    func testAnswersMayComeLater() {
        let main = UUID()
        var replies: [(Bool?) -> Void] = []
        var gone: [String]?
        WebsiteDarkModeHistory.hostsWithoutVisits(["a.example", "b.example"], storages: [main], ask: { _, _, reply in replies.append(reply) }) { gone = $0 }
        XCTAssertEqual(replies.count, 1, "one question at a time")
        replies[0](false)
        XCTAssertNil(gone)
        XCTAssertEqual(replies.count, 2)
        replies[1](true)
        XCTAssertEqual(gone, ["a.example"])
    }

    func testHostsAreRemovedFromOneProfileOnly() {
        var sites = WebsiteDarkModeSites()
        let other = UUID()
        sites.set(.on, forHost: "a.example", profile: profile)
        sites.set(.off, forHost: "b.example", profile: profile)
        sites.set(.on, forHost: "a.example", profile: other)
        XCTAssertFalse(sites.removeHosts(["z.example"], profile: profile))
        XCTAssertFalse(sites.removeHosts([], profile: profile))
        XCTAssertTrue(sites.removeHosts(["a.example", "z.example"], profile: profile))
        XCTAssertEqual(sites.choices(for: profile), ["b.example": .off])
        XCTAssertEqual(sites.choices(for: other), ["a.example": .on], "another profile's history is its own")
        XCTAssertTrue(sites.removeHosts(["b.example"], profile: profile))
        XCTAssertNil(sites.scopes[profile.uuidString], "a profile with no site left is not named")
        XCTAssertFalse(sites.removeHosts(["a.example"], profile: UUID()))
    }

    // MARK: Reading the history (a "no" must be certain)

    /// A storage's history: its pages newest first, a list of recent pages
    /// that reaches `recentLimit` of them, and a text search.
    private final class History {
        var pages: [String] = []
        var recentLimit = 1000
        var refuses = false
        var searchIsBroken = false
        var queries: [String] = []
        var query: WebsiteDarkModeHistory.Query {
            { [self] _, text, reply in
                queries.append(text)
                guard !refuses else { return reply(nil) }
                if text.isEmpty { return reply(Array(pages.prefix(recentLimit))) }
                reply(searchIsBroken ? [] : pages.filter { $0.contains(text) })
            }
        }
        func hasVisit(_ host: String) -> Bool?? {
            var answer: Bool??
            WebsiteDarkModeHistory.Reader(query: query).ask(UUID(), host) { answer = .some($0) }
            return answer
        }
    }

    func testARecentPageOfTheHostIsAVisitWithoutASearch() {
        let history = History()
        history.pages = ["https://news.example/a", "https://bank.example/"]
        XCTAssertEqual(history.hasVisit("news.example"), .some(true))
        XCTAssertEqual(history.queries, [""], "the list of recent pages is enough")
    }

    func testAHistoryWithNoWebPageHasNoVisitToAnySite() {
        let history = History()
        XCTAssertEqual(history.hasVisit("news.example"), .some(false), "all history cleared")
        history.pages = ["chrome://settings/", "file:///Users/someone/notes.html"]
        XCTAssertEqual(history.hasVisit("news.example"), .some(false), "what is left names no website")
    }

    func testAnOlderVisitIsFoundByTheSearchAndOnlyAPageOfTheHostCounts() {
        let history = History()
        history.pages = ["https://recent.example/", "https://other.example/?from=news.example", "https://news.example/old"]
        history.recentLimit = 1
        XCTAssertEqual(history.hasVisit("news.example"), .some(true))
        XCTAssertEqual(history.queries, ["", "news.example"])
        // Only the page that mentions the host is left: not a visit to it.
        history.pages.removeLast()
        history.queries = []
        XCTAssertEqual(history.hasVisit("news.example"), .some(false))
        XCTAssertEqual(history.queries, ["", "news.example", "recent.example"], "the no is believed after the search found a host that is there")
    }

    func testANoIsNotBelievedFromASearchThatCannotFindWhatIsThere() {
        let history = History()
        history.pages = ["https://recent.example/", "https://news.example/old"]
        history.recentLimit = 1
        history.searchIsBroken = true
        XCTAssertEqual(history.hasVisit("news.example"), .some(nil), "it cannot say: the choice is kept")
        history.searchIsBroken = false
        history.refuses = true
        XCTAssertEqual(history.hasVisit("news.example"), .some(nil), "a refused query cannot say either")
    }

    func testOneCheckReadsTheRecentPagesAndTheControlOncePerStorage() {
        let history = History()
        history.pages = ["https://recent.example/"]
        let reader = WebsiteDarkModeHistory.Reader(query: history.query)
        let storage = UUID()
        var answers: [Bool?] = []
        for host in ["a.example", "b.example", "recent.example"] { reader.ask(storage, host) { answers.append($0) } }
        XCTAssertEqual(answers, [false, false, true])
        XCTAssertEqual(history.queries, ["", "a.example", "recent.example", "b.example"])
        reader.ask(UUID(), "a.example") { answers.append($0) }
        XCTAssertEqual(history.queries.suffix(3), ["", "a.example", "recent.example"], "another storage is read for itself")
    }
}
