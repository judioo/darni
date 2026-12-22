import XCTest
@testable import ReArc
@testable import SidebarModel

final class EngineLaunchOptionsTests: XCTestCase {

    func testDefaultsToWebKit() {
        let options = EngineLaunchOptions.parse(arguments: ["ReArc"], environment: [:])
        XCTAssertEqual(options, EngineLaunchOptions(engine: .webkit, selfTest: false))
    }

    func testEnvironmentSelectsChromium() {
        let options = EngineLaunchOptions.parse(arguments: ["ReArc"], environment: ["REARC_ENGINE": "Chromium"])
        XCTAssertEqual(options.engine, .chromium)
    }

    func testFlagOverridesEnvironment() {
        let toWebKit = EngineLaunchOptions.parse(
            arguments: ["ReArc", "--rearc-engine=webkit"],
            environment: ["REARC_ENGINE": "chromium"]
        )
        XCTAssertEqual(toWebKit.engine, .webkit)
        let toChromium = EngineLaunchOptions.parse(arguments: ["ReArc", "--rearc-engine=chromium"], environment: [:])
        XCTAssertEqual(toChromium.engine, .chromium)
    }

    func testUnknownValuesFallBackToWebKit() {
        XCTAssertEqual(EngineLaunchOptions.parse(arguments: ["ReArc"], environment: ["REARC_ENGINE": "blink"]).engine, .webkit)
        XCTAssertEqual(EngineLaunchOptions.parse(arguments: ["ReArc", "--rearc-engine=gecko"], environment: [:]).engine, .webkit)
    }

    func testSelfTestImpliesChromium() {
        let options = EngineLaunchOptions.parse(
            arguments: ["ReArc", "--rearc-engine=webkit", "--rearc-selftest"],
            environment: [:]
        )
        XCTAssertEqual(options, EngineLaunchOptions(engine: .chromium, selfTest: true, source: .selfTest))
    }

    // MARK: LaunchServices launches of the Chromium bundle (Finder, Dock, `open`, links)

    private let chromiumBundle: [String: Any] = [
        "ReArcDefaultEngine": "chromium",
        "NSPrincipalClass": "BrowserCrApplication",
    ]

    func testChromiumBundleDefaultsToChromiumWithoutAnEngineChoice() {
        let options = EngineLaunchOptions.parse(arguments: ["ReArc"], environment: [:], infoDictionary: chromiumBundle)
        XCTAssertEqual(options.engine, .chromium)
        XCTAssertEqual(options.source, .infoPlist)
        // LaunchServices passes -psn_ arguments on some systems; they are not engine choices.
        let finder = EngineLaunchOptions.parse(arguments: ["ReArc", "-psn_0_12345"], environment: [:], infoDictionary: chromiumBundle)
        XCTAssertEqual(finder.engine, .chromium)
    }

    func testEnvironmentAndFlagStillOverrideTheBundleDefault() {
        let environment = EngineLaunchOptions.parse(arguments: ["ReArc"], environment: ["REARC_ENGINE": "webkit"], infoDictionary: chromiumBundle)
        XCTAssertEqual(environment.engine, .webkit)
        XCTAssertEqual(environment.source, .environment)
        let flag = EngineLaunchOptions.parse(arguments: ["ReArc", "--rearc-engine=webkit"], environment: [:], infoDictionary: chromiumBundle)
        XCTAssertEqual(flag.source, .argument)
    }

    func testWebKitBundleKeepsTheWebKitDefault() {
        let options = EngineLaunchOptions.parse(arguments: ["ReArc"], environment: [:], infoDictionary: ["NSPrincipalClass": "NSApplication"])
        XCTAssertEqual(options, EngineLaunchOptions(engine: .webkit, selfTest: false))
        XCTAssertFalse(EngineLaunchOptions.applicationClassRequiresChromium(infoDictionary: ["NSPrincipalClass": "NSApplication"]) { _ in true })
    }

    func testChromiumApplicationClassNeverRunsTheWebKitPath() {
        let requires = EngineLaunchOptions.applicationClassRequiresChromium(infoDictionary: chromiumBundle) { $0 == "BrowserCrApplication" }
        XCTAssertTrue(requires)
        let asked = EngineLaunchOptions.parse(arguments: ["ReArc", "--rearc-engine=webkit"], environment: [:], infoDictionary: chromiumBundle)
        let resolved = asked.resolvingApplicationClass(requiresChromium: requires)
        XCTAssertEqual(resolved.engine, .chromium, "WebKit would abort in +[BrowserCrApplication initialize]")
        XCTAssertEqual(resolved.source, .applicationClass)
        // A bundle without the key (an older build) is caught the same way.
        let old = EngineLaunchOptions.parse(arguments: ["ReArc"], environment: [:], infoDictionary: ["NSPrincipalClass": "BrowserCrApplication"])
        XCTAssertEqual(old.resolvingApplicationClass(requiresChromium: true).engine, .chromium)
        // The class is absent when the framework did not load: AppKit falls back to NSApplication.
        XCTAssertFalse(EngineLaunchOptions.applicationClassRequiresChromium(infoDictionary: chromiumBundle) { _ in false })
        XCTAssertEqual(old.resolvingApplicationClass(requiresChromium: false).engine, .webkit)
    }

    func testLaunchProbeIsNotAnEngineChoice() {
        let options = EngineLaunchOptions.parse(arguments: ["ReArc", "--rearc-launch-probe=/tmp/probe.txt"], environment: [:],
                                                infoDictionary: chromiumBundle)
        XCTAssertEqual(options.launchProbePath, "/tmp/probe.txt")
        XCTAssertEqual(options.source, .infoPlist)
        XCTAssertFalse(options.selfTest)
        XCTAssertNil(EngineLaunchOptions.parse(arguments: ["ReArc", "--rearc-launch-probe="], environment: [:]).launchProbePath)
    }

    func testExecutablePathIsNotParsedAsFlag() {
        let options = EngineLaunchOptions.parse(arguments: ["--rearc-selftest"], environment: [:])
        XCTAssertFalse(options.selfTest)
    }
}

final class ChromiumBoostPlanTests: XCTestCase {

    private func runtimeEntry(
        id: UUID = UUID(),
        order: Int = 0,
        scope: [BoostHostRule],
        cssRules: [BoostCSSRule] = [],
        js: String? = nil,
        scriptUserEnabled: Bool = true
    ) -> BoostRuntimeEntry {
        BoostRuntimeEntry(
            packageID: id,
            order: order,
            hostScope: scope,
            css: cssRules.map(\.css).joined(separator: "\n"),
            cssRules: cssRules,
            js: js,
            scriptUserEnabled: scriptUserEnabled
        )
    }

    func testMapsScopesSchemesAndContent() {
        let id = UUID(uuidString: "5E1F7E57-B005-4000-8000-0000000000AA")!
        let plan = ChromiumBoostPlan.entries(from: [
            runtimeEntry(
                id: id,
                scope: [
                    BoostHostRule(host: "Example.com", hostMatch: .registrable, schemes: ["https", "HTTP"]),
                    BoostHostRule(host: "docs.example.org", hostMatch: .exact, pathPrefix: "/guide", schemes: ["http"]),
                ],
                cssRules: [BoostCSSRule(id: "a", css: "body{color:red}"), BoostCSSRule(id: "b", css: "p{margin:0}")],
                js: "console.log(1)"
            ),
        ])
        XCTAssertEqual(plan, [
            ChromiumBoostPlan.Entry(
                id: "5e1f7e57-b005-4000-8000-0000000000aa",
                scopes: [
                    .init(host: "example.com", pathPrefix: "", includeSubdomains: true, schemeMask: 3),
                    .init(host: "docs.example.org", pathPrefix: "/guide", includeSubdomains: false, schemeMask: 1),
                ],
                runAt: ChromiumBoostPlan.runAtDocumentEnd,
                source: "console.log(1)",
                css: "body{color:red}\np{margin:0}"
            ),
        ])
        XCTAssertEqual(ChromiumBoostPlan.scriptIDs(in: plan), ["5e1f7e57-b005-4000-8000-0000000000aa"])
    }

    func testOrdersByBoostOrder() {
        let first = UUID()
        let second = UUID()
        let scope = [BoostHostRule(host: "example.com")]
        let plan = ChromiumBoostPlan.entries(from: [
            runtimeEntry(id: second, order: 5, scope: scope, cssRules: [BoostCSSRule(id: "x", css: "a{}")]),
            runtimeEntry(id: first, order: 1, scope: scope, cssRules: [BoostCSSRule(id: "y", css: "b{}")]),
        ])
        XCTAssertEqual(plan.map(\.id), [first.uuidString.lowercased(), second.uuidString.lowercased()])
    }

    func testScriptOmittedWhenUserDisabledScripts() {
        let plan = ChromiumBoostPlan.entries(from: [
            runtimeEntry(
                scope: [BoostHostRule(host: "example.com")],
                cssRules: [BoostCSSRule(id: "a", css: "body{}")],
                js: "alert(1)",
                scriptUserEnabled: false
            ),
        ])
        XCTAssertEqual(plan.count, 1)
        XCTAssertEqual(plan[0].source, "")
        XCTAssertTrue(ChromiumBoostPlan.scriptIDs(in: plan).isEmpty)
    }

    func testDropsEntriesWithNothingToInject() {
        let plan = ChromiumBoostPlan.entries(from: [
            runtimeEntry(scope: [BoostHostRule(host: "example.com")], js: "alert(1)", scriptUserEnabled: false),
            runtimeEntry(scope: [BoostHostRule(host: "example.com")], cssRules: [BoostCSSRule(id: "e", css: "")]),
        ])
        XCTAssertTrue(plan.isEmpty)
    }

    func testDropsUnsupportedSchemesAndSharedHostingSuffixes() {
        let plan = ChromiumBoostPlan.entries(from: [
            runtimeEntry(
                scope: [
                    BoostHostRule(host: "example.com", schemes: ["ftp"]),
                    BoostHostRule(host: "github.io", hostMatch: .registrable),
                    BoostHostRule(host: "me.github.io", hostMatch: .exact),
                ],
                cssRules: [BoostCSSRule(id: "a", css: "body{}")]
            ),
            runtimeEntry(
                scope: [BoostHostRule(host: "vercel.app", hostMatch: .registrable)],
                cssRules: [BoostCSSRule(id: "b", css: "body{}")]
            ),
        ])
        XCTAssertEqual(plan.count, 1)
        XCTAssertEqual(plan[0].scopes, [.init(host: "me.github.io", pathPrefix: "", includeSubdomains: false, schemeMask: 2)])
    }
}

final class ReleaseLaunchSecurityTests: XCTestCase {
    func testReleaseOnlyPassesProfileSelectionToChromium() {
        let attacks = ["--remote-debugging-port=9222", "--remote-debugging-pipe", "--no-sandbox",
                       "--disable-web-security", "--enable-features=Evil", "--load-extension=/tmp/x",
                       "--host-resolver-rules=MAP * evil", "--rearc-selftest", "https://evil.test"]
        let result = ChromiumLaunchArguments.browserArguments(
            ["ReArc"] + attacks + ["--user-data-dir=/isolated", "--profile-directory", "Profile 2"],
            defaultUserDataDir: { XCTFail("explicit profile"); return "/unused" }, keychain: .system, isRelease: true)
        XCTAssertEqual(result, ["ReArc", "--user-data-dir=/isolated", "--profile-directory=Profile 2"])
        XCTAssertEqual(ChromiumLaunchArguments.browserArguments(["ReArc"] + attacks,
            defaultUserDataDir: { "/isolated" }, keychain: .system, isRelease: true),
                       ["ReArc", "--user-data-dir=/isolated"])
    }

    /// RC-0.1.0-602 T-04: a shipped bundle's engine profile is always ReArc's own.
    func testShippedBundleNeverTakesAUserDataDirAndProfileNamesStayInside() {
        let argv = ["ReArc", "--user-data-dir=/tmp/prepared", "--user-data-dir", "/tmp/other", "--profile-directory=Profile 2"]
        XCTAssertEqual(ChromiumLaunchArguments.browserArguments(argv, defaultUserDataDir: { "/Users/x/Library/Application Support/ReArc/Chromium" },
                                                                keychain: .system, isRelease: true, isShipped: true),
                       ["ReArc", "--profile-directory=Profile 2", "--user-data-dir=/Users/x/Library/Application Support/ReArc/Chromium"])
        XCTAssertEqual(ChromiumLaunchArguments.browserArguments(argv, defaultUserDataDir: { XCTFail("explicit"); return "" },
                                                                keychain: .system, isRelease: true, isShipped: false),
                       ["ReArc", "--user-data-dir=/tmp/prepared", "--user-data-dir=/tmp/other", "--profile-directory=Profile 2"],
                       "the bundle release.sh is verifying keeps its throwaway profiles")
        for escape in ["../../../tmp/evil", "..", ".", "a/b", "/tmp/x", ""] {
            XCTAssertEqual(ChromiumLaunchArguments.releaseArguments(["ReArc", "--profile-directory=" + escape]), ["ReArc"], escape)
        }
        XCTAssertTrue(ChromiumLaunchArguments.isPlainProfileDirectory("Default"))
        XCTAssertTrue(ChromiumLaunchArguments.isPlainProfileDirectory("Profile 3"))
    }

    /// Security INCIDENT-2026-11-30: the engine's own filter is the second layer; in a shipped
    /// bundle the shell already drops the host mapping, TLS key log and net log switches, in both
    /// "=value" and separate-value forms and with one dash.
    func testAShippedBundleDropsHostRulesKeyLogAndNetLog() {
        let attacks = ["--host-rules=MAP * 10.0.0.1", "--host-rules", "MAP * 10.0.0.1",
                       "--host-resolver-rules=MAP * 10.0.0.1", "-host-resolver-rules=MAP * 10.0.0.1",
                       "--ssl-key-log-file=/tmp/keys", "--ssl-key-log-file", "/tmp/keys",
                       "--log-net-log=/tmp/net.json", "--log-net-log", "/tmp/net.json", "--net-log-capture-mode=Everything"]
        let result = ChromiumLaunchArguments.browserArguments(
            ["ReArc"] + attacks + ["--profile-directory=Default"],
            defaultUserDataDir: { "/Users/x/Library/Application Support/ReArc/Chromium" },
            keychain: .system, isRelease: true, isShipped: true)
        XCTAssertEqual(result, ["ReArc", "--profile-directory=Default",
                                "--user-data-dir=/Users/x/Library/Application Support/ReArc/Chromium"])
        for name in ["host-rules", "host-resolver-rules", "ssl-key-log-file", "log-net-log", "net-log-capture-mode"] {
            XCTAssertFalse(result.contains { $0.contains(name) }, name)
        }
    }

    /// A shipped bundle given a data folder refuses to start rather than open the person's own data.
    func testAShippedBundleRefusesADataFolderOrProfileFolder() {
        XCTAssertNotNil(ShippedBuild.launchRefusal(arguments: ["ReArc"], environment: ["REARC_DATA_DIR": "/tmp/x"], shipped: true))
        XCTAssertNotNil(ShippedBuild.launchRefusal(arguments: ["ReArc", "--user-data-dir=/tmp/x"], environment: [:], shipped: true))
        XCTAssertNotNil(ShippedBuild.launchRefusal(arguments: ["ReArc", "--user-data-dir", "/tmp/x"], environment: [:], shipped: true))
        XCTAssertNil(ShippedBuild.launchRefusal(arguments: ["ReArc", "-psn_0_1", "https://x.test"], environment: ["REARC_DATA_DIR": ""], shipped: true))
        XCTAssertNil(ShippedBuild.launchRefusal(arguments: ["ReArc", "--user-data-dir=/tmp/x"], environment: ["REARC_DATA_DIR": "/tmp/x"], shipped: false))
    }

    /// Profiles made by builds 500 to 564 abort without these features (build 602), and the
    /// engine runs the testing config with Safe Browsing's v5 lists turned off (608), so every
    /// launch passes both, after whatever argv says.
    func testPersistedProfileFeaturesReachTheEngineInEveryLaunch() {
        let feature = ChromiumLaunchArguments.enabledEngineFeatures
        // Then the engine's AI features (security NA-01; testEveryLaunchTurnsOffTheEnginesAIFeatures
        // checks that list), AimEnabled and AimUrlNavigationFetchEnabled among them.
        let shipped = "--disable-features=SafeBrowsingLocalListsUseSBv5,LazyBrowserInterfaceBroker,PreemptiveSodaDownload,"
            + "RemoveOldDownloadsFromHistory,TriggerNetworkDataMigration,TopChromeWebUISharedRenderer,OmniboxEverywhere,Dictation,"
            + "RemoteActorCredentialSharing,RemoteActorCredentialSharingSearch,ContextHub,AutofillAmbientAutofill,MainNodeAnnotations,"
            + "ScheduledRestart,GlicHotkeyLocalScope,TransientKeepAlivePolicy,ApiTabsSplitView,"
            + "KeepAliveBrowserProcessAlive,KeepNtpRendererAlive,HashPrefixRealTimeLookupsOnIncognitoAndGuest,"
            + "TopChromeWebUIPrerendering,Prewarm,PrewarmPageLoadAndTabSwitchAfterPaintTrigger,"
            + "SearchEnginePrewarmDictionaryOnPreconnect,AutofillOnTypingIgnoresAutocompleteOff,"
            + "AutofillShowGmailOtpSuggestions,AutofillOtpCoordinator,SiteTokenProviderEnabled,"
            + "PrivateInsightsFeature,PrivateInsightsUploadTaskPipeline,PrivateInsightsStorageAccess,"
            + "AutofillServerCommunication,PreconnectToSearch,DeviceBoundSessionsDsePrewarmer,"
            + ChromiumLaunchArguments.noAIEngineFeatureNames.joined(separator: ",")
        XCTAssertTrue(feature.contains("PrepopulatedEnginesMigration") && feature.contains("ApplySearchEngineTypeMigration"))
        XCTAssertEqual(ChromiumLaunchArguments.disabledEngineFeatures, shipped)
        XCTAssertEqual(ChromiumLaunchArguments.disabledEngineFeatures(isShipped: true), shipped)
        XCTAssertEqual(ChromiumLaunchArguments.disabledEngineFeatures(isShipped: false), shipped + ",KeychainKeyProviderUserDataDirProtection")
        // Development, the bundle release.sh is verifying, and the shipped bundle.
        for (isRelease, isShipped) in [(false, false), (true, false), (true, true)] {
            let disabled = ChromiumLaunchArguments.disabledEngineFeatures(isShipped: isShipped)
            for argv in [["ReArc"], ["ReArc", "--enable-features=Other", "--disable-features=PrepopulatedEnginesMigration"]] {
                let arguments = ChromiumLaunchArguments.engineArguments(argv, defaultUserDataDir: { "/data" }, keychain: .system,
                                                                       isRelease: isRelease, isShipped: isShipped)
                let mode = "release \(isRelease), shipped \(isShipped), argv \(argv)"
                XCTAssertEqual(Array(arguments.suffix(2)), [feature, disabled], mode)
                XCTAssertEqual(arguments.last { $0.hasPrefix("--disable-features=") }, disabled, "Chromium keeps the last one; \(mode)")
                XCTAssertEqual(Array(arguments.dropLast(2)), ChromiumLaunchArguments.browserArguments(
                    argv, defaultUserDataDir: { "/data" }, keychain: .system, isRelease: isRelease, isShipped: isShipped)
                    + ChromiumLaunchArguments.everyLaunchSwitches, mode)
            }
        }
        XCTAssertEqual(Array(ChromiumLaunchArguments.engineArguments(["ReArc"], defaultUserDataDir: { "/d" }, keychain: .devMock,
                                                                     isRelease: false, isShipped: false).suffix(2)),
                       [feature, ChromiumLaunchArguments.disabledEngineFeatures(isShipped: false)])
    }

    /// Chromium runs its stack sampling profiler in every build without Chrome's branding: it stops
    /// the browser, graphics and network threads ten times a second for the first 30 seconds of
    /// each start (and again in bursts), for reports nobody sends. Every launch turns it off:
    /// shipped, verification and development, the bench and the self-test, whatever argv carried.
    func testNoLaunchRunsTheStackSamplingProfiler() {
        let off = "--disable-stack-profiler"
        // The whole list: a new engine switch in every launch is security's to rule on.
        XCTAssertEqual(ChromiumLaunchArguments.everyLaunchSwitches, [off])
        for argv in [["ReArc"], ["ReArc", "--start-stack-profiler"], ["ReArc", off]] {
            for (isRelease, isShipped) in [(false, false), (true, false), (true, true)] {
                let launch = ChromiumLaunchArguments.engineArguments(argv, defaultUserDataDir: { "/data" },
                                                                     keychain: .system, isRelease: isRelease, isShipped: isShipped)
                for arguments in [launch, ChromiumLaunchArguments.benchArguments(launch), ChromiumLaunchArguments.selfTestArguments(launch)] {
                    XCTAssertTrue(arguments.contains(off), "argv \(argv), release \(isRelease), shipped \(isShipped): \(arguments)")
                }
                if isRelease { XCTAssertFalse(launch.contains("--start-stack-profiler"), "\(launch)") }
            }
        }
    }

    /// Chromium 156's testing config kept tracked preferences from being healed through the old,
    /// weaker hash (`DisallowLegacyPrefMacFallback`); Chromium 159's no longer sets it and its
    /// default is off. Every launch names it, the self-test's own `--enable-features` included, so
    /// Darni keeps the protection every release up to 1517 had.
    func testEveryLaunchKeepsTrackedPreferencesFromTheLegacyHash() throws {
        let name = "DisallowLegacyPrefMacFallback"
        XCTAssertTrue(ChromiumLaunchArguments.enabledEngineFeatureNames.contains(name))
        for (isRelease, isShipped) in [(false, false), (true, false), (true, true)] {
            let launch = ChromiumLaunchArguments.engineArguments(["ReArc", "--enable-features=Other"], defaultUserDataDir: { "/data" },
                                                                 keychain: .system, isRelease: isRelease, isShipped: isShipped)
            for arguments in [launch, ChromiumLaunchArguments.benchArguments(launch), ChromiumLaunchArguments.selfTestArguments(launch)] {
                let last = try XCTUnwrap(arguments.last { $0.hasPrefix("--enable-features=") })
                let features = last.dropFirst("--enable-features=".count).split(separator: ",").map { $0.split(separator: ":")[0] }
                XCTAssertTrue(features.contains(Substring(name)), "release \(isRelease), shipped \(isShipped): \(last)")
                XCTAssertFalse(arguments.contains { $0.hasPrefix("--disable-features=") && $0.contains(name) })
            }
        }
        // Not turned on: Chromium 159 no longer has the code behind these two (security, 2026-11-29).
        for gone in ["ReduceAcceptLanguage", "ReduceAcceptLanguageHTTP"] {
            XCTAssertFalse(ChromiumLaunchArguments.enabledEngineFeatures.contains(gone))
            XCTAssertFalse(ChromiumLaunchArguments.selfTestFreezeSwitch.contains(gone))
        }
    }

    /// Security NA-04 review (12-02, low): Chromium 159's testing config turns
    /// `CompressionDictionaryTransportRequireKnownRootCert` off, Chrome has it on (compression
    /// dictionaries only over a connection to a publicly known root). Every launch names it in its
    /// last `--enable-features`: shipped, verification and development, the bench and the self-test,
    /// whatever argv carried, and no `--disable-features` turns it off.
    func testEveryLaunchKeepsCompressionDictionariesToKnownRoots() throws {
        let name = "CompressionDictionaryTransportRequireKnownRootCert"
        XCTAssertTrue(ChromiumLaunchArguments.enabledEngineFeatureNames.contains(name))
        for argv in [["ReArc"], ["ReArc", "--enable-features=Other"], ["ReArc", "--disable-features=\(name)"]] {
            for (isRelease, isShipped) in [(false, false), (true, false), (true, true)] {
                let launch = ChromiumLaunchArguments.engineArguments(argv, defaultUserDataDir: { "/data" },
                                                                     keychain: .system, isRelease: isRelease, isShipped: isShipped)
                for arguments in [launch, ChromiumLaunchArguments.benchArguments(launch), ChromiumLaunchArguments.selfTestArguments(launch)] {
                    let on = try XCTUnwrap(arguments.last { $0.hasPrefix("--enable-features=") })
                    let names = on.dropFirst("--enable-features=".count).split(separator: ",").map { String($0.split(separator: ":")[0]) }
                    XCTAssertTrue(names.contains(name), "argv \(argv), release \(isRelease), shipped \(isShipped): \(on)")
                    let off = try XCTUnwrap(arguments.last { $0.hasPrefix("--disable-features=") })
                    XCTAssertFalse(off.split(separator: ",").contains { $0.split(separator: "<")[0].hasSuffix(name) },
                                   "argv \(argv), release \(isRelease): \(off)")
                }
            }
        }
    }

    /// Security DM-01: Chromium 159's separate profile for its window WebUIs lacks a preference overlay tab/105
    /// reads on every navigation commit, so a page in it stops the engine on a CHECK. Until
    /// tab/105 is fixed, `TopChromeWebUISharedRenderer` (on in the testing config) is in the last
    /// `--disable-features` of every launch: shipped, verification and development, the bench and
    /// the self-test, whatever argv carried, and in no `--enable-features`.
    func testEveryLaunchKeepsChromesWindowWebUIsInThePersonsProfile() throws {
        let feature = "TopChromeWebUISharedRenderer"
        for isShipped in [true, false] {
            XCTAssertTrue(ChromiumLaunchArguments.disabledEngineFeatureNames(isShipped: isShipped).contains(feature))
        }
        XCTAssertFalse((ChromiumLaunchArguments.persistedProfileFeatureNames + ChromiumLaunchArguments.enabledEngineFeatureNames).contains(feature))
        for argv in [["ReArc"], ["ReArc", "--disable-features=Other"], ["ReArc", "--enable-features=\(feature)"]] {
            for (isRelease, isShipped) in [(false, false), (true, false), (true, true)] {
                let launch = ChromiumLaunchArguments.engineArguments(argv, defaultUserDataDir: { "/data" },
                                                                     keychain: .system, isRelease: isRelease, isShipped: isShipped)
                for arguments in [launch, ChromiumLaunchArguments.benchArguments(launch), ChromiumLaunchArguments.selfTestArguments(launch)] {
                    let last = try XCTUnwrap(arguments.last { $0.hasPrefix("--disable-features=") })
                    let off = last.dropFirst("--disable-features=".count).split(separator: ",").map { String($0.split(separator: "<")[0]) }
                    XCTAssertTrue(off.contains(feature), "argv \(argv), release \(isRelease), shipped \(isShipped): \(last)")
                    if let on = arguments.last(where: { $0.hasPrefix("--enable-features=") }) {
                        XCTAssertFalse(on.split(separator: ",").contains { $0.hasPrefix(feature) }, "argv \(argv), release \(isRelease): \(on)")
                    }
                }
            }
        }
    }

    /// Owner, 2026-12-03 ("when I close some heavy tabs, the total is not reduced"): Chromium 159's
    /// testing config turns on `TransientKeepAlivePolicy`, which keeps every renderer for 23
    /// seconds after its last page went, with all of its memory. It is in the last
    /// `--disable-features` of every launch (shipped, verification and development, the bench and
    /// the self-test, whatever argv carried) and in no `--enable-features` Darni adds, so a closed
    /// tab's process ends at once. `TrackEmptyRendererProcessesForReuse`, the study's other
    /// feature, is Chromium's default on a Mac and keeps no process by itself: it stays as it is.
    func testEveryLaunchLetsAClosedTabsProcessEndAtOnce() throws {
        XCTAssertFalse(ChromiumLaunchArguments.disabledEngineFeatureNames.contains("TrackEmptyRendererProcessesForReuse"))
        for feature in ["TransientKeepAlivePolicy"] {
            for isShipped in [true, false] {
                XCTAssertTrue(ChromiumLaunchArguments.disabledEngineFeatureNames(isShipped: isShipped).contains(feature))
            }
            XCTAssertFalse((ChromiumLaunchArguments.persistedProfileFeatureNames + ChromiumLaunchArguments.enabledEngineFeatureNames).contains(feature))
            for argv in [["ReArc"], ["ReArc", "--disable-features=Other"], ["ReArc", "--enable-features=\(feature)"]] {
                for (isRelease, isShipped) in [(false, false), (true, false), (true, true)] {
                    let launch = ChromiumLaunchArguments.engineArguments(argv, defaultUserDataDir: { "/data" },
                                                                         keychain: .system, isRelease: isRelease, isShipped: isShipped)
                    for arguments in [launch, ChromiumLaunchArguments.benchArguments(launch), ChromiumLaunchArguments.selfTestArguments(launch)] {
                        let last = try XCTUnwrap(arguments.last { $0.hasPrefix("--disable-features=") })
                        let off = last.dropFirst("--disable-features=".count).split(separator: ",").map { String($0.split(separator: "<")[0]) }
                        XCTAssertTrue(off.contains(feature), "\(feature): argv \(argv), release \(isRelease), shipped \(isShipped): \(last)")
                        if let on = arguments.last(where: { $0.hasPrefix("--enable-features=") }) {
                            XCTAssertFalse(on.split(separator: ",").contains { $0.hasPrefix(feature) }, "\(feature): argv \(argv), release \(isRelease): \(on)")
                        }
                    }
                }
            }
        }
    }

    /// Security NA-04: Chromium 159's testing config turns on `OmniboxEverywhere` (a controller made
    /// at engine start that can register a system-wide hotkey) and `Dictation` (Chrome's dictation:
    /// a global hotkey and speech recognition), and, from security's review of all its Mac features
    /// at 159.0.8154.56, seven more Darni does not use. Every one is in the last `--disable-features`
    /// of every launch: shipped, verification and development, the bench and the self-test,
    /// whatever argv carried, and in no `--enable-features` Darni adds.
    func testEveryLaunchTurnsOffTheEnginesGlobalHotkeyFeatures() throws {
        for feature in ["OmniboxEverywhere", "Dictation", "RemoteActorCredentialSharing", "RemoteActorCredentialSharingSearch",
                        "ContextHub", "AutofillAmbientAutofill", "MainNodeAnnotations", "ScheduledRestart", "GlicHotkeyLocalScope",
                        "OnDeviceWebSpeech", "OnDeviceWebSpeechGeminiNano"] {
            for isShipped in [true, false] {
                XCTAssertTrue(ChromiumLaunchArguments.disabledEngineFeatureNames(isShipped: isShipped).contains(feature))
            }
            XCTAssertFalse((ChromiumLaunchArguments.persistedProfileFeatureNames + ChromiumLaunchArguments.enabledEngineFeatureNames).contains(feature))
            for argv in [["ReArc"], ["ReArc", "--disable-features=Other"], ["ReArc", "--enable-features=\(feature)"]] {
                for (isRelease, isShipped) in [(false, false), (true, false), (true, true)] {
                    let launch = ChromiumLaunchArguments.engineArguments(argv, defaultUserDataDir: { "/data" },
                                                                         keychain: .system, isRelease: isRelease, isShipped: isShipped)
                    for arguments in [launch, ChromiumLaunchArguments.benchArguments(launch), ChromiumLaunchArguments.selfTestArguments(launch)] {
                        let last = try XCTUnwrap(arguments.last { $0.hasPrefix("--disable-features=") })
                        let off = last.dropFirst("--disable-features=".count).split(separator: ",").map { String($0.split(separator: "<")[0]) }
                        XCTAssertTrue(off.contains(feature), "\(feature): argv \(argv), release \(isRelease), shipped \(isShipped): \(last)")
                    }
                }
            }
        }
    }

    /// Security's rulings at the move to Chromium 160 (security/RULING-BUMP-160-first-inputs.md,
    /// 2026-12-13): what 160's testing config newly turns on for the Mac and Darni must not run,
    /// `Prewarm` and `PrivateInsightsFeature` (on by default), and the AI features of that pin. No
    /// process kept after the last window or for Chrome's new tab page, no real-time Safe Browsing
    /// lookup from a private window or a container, no toolbar or search page loaded ahead of the
    /// person, no autofill in a field marked `autocomplete=off`, no Gmail one-time codes, no site
    /// token component, no Private Insights upload. Every one is in the last `--disable-features`
    /// of every launch: shipped, verification and development, the bench and the self-test,
    /// whatever argv carried, and in no `--enable-features` Darni adds.
    func testEveryLaunchTurnsOffWhatChromium160WouldStart() throws {
        let ruled = ["KeepAliveBrowserProcessAlive", "KeepNtpRendererAlive", "HashPrefixRealTimeLookupsOnIncognitoAndGuest",
                     "TopChromeWebUIPrerendering", "Prewarm", "PrewarmPageLoadAndTabSwitchAfterPaintTrigger",
                     "SearchEnginePrewarmDictionaryOnPreconnect", "AutofillOnTypingIgnoresAutocompleteOff",
                     "AutofillShowGmailOtpSuggestions", "AutofillOtpCoordinator", "SiteTokenProviderEnabled",
                     "PrivateInsightsFeature", "PrivateInsightsUploadTaskPipeline", "PrivateInsightsStorageAccess",
                     "ComposeEligible", "DevToolsUseGcaApi", "AutofillAiWalletPrivatePasses"]
        XCTAssertEqual(Set(ruled).count, 17)
        for feature in ruled {
            for isShipped in [true, false] {
                XCTAssertTrue(ChromiumLaunchArguments.disabledEngineFeatureNames(isShipped: isShipped).contains(feature), feature)
            }
            XCTAssertFalse((ChromiumLaunchArguments.persistedProfileFeatureNames + ChromiumLaunchArguments.enabledEngineFeatureNames).contains(feature))
            for argv in [["ReArc"], ["ReArc", "--disable-features=Other"], ["ReArc", "--enable-features=\(feature)"]] {
                for (isRelease, isShipped) in [(false, false), (true, false), (true, true)] {
                    let launch = ChromiumLaunchArguments.engineArguments(argv, defaultUserDataDir: { "/data" },
                                                                         keychain: .system, isRelease: isRelease, isShipped: isShipped)
                    for arguments in [launch, ChromiumLaunchArguments.benchArguments(launch), ChromiumLaunchArguments.selfTestArguments(launch)] {
                        let last = try XCTUnwrap(arguments.last { $0.hasPrefix("--disable-features=") })
                        let off = last.dropFirst("--disable-features=".count).split(separator: ",").map { String($0.split(separator: "<")[0]) }
                        XCTAssertTrue(off.contains(feature), "\(feature): argv \(argv), release \(isRelease), shipped \(isShipped): \(last)")
                        if let on = arguments.last(where: { $0.hasPrefix("--enable-features=") }) {
                            XCTAssertFalse(on.split(separator: ",").contains { $0.hasPrefix(feature) }, "\(feature): argv \(argv), release \(isRelease): \(on)")
                        }
                    }
                }
            }
        }
        // The process-lifetime ones are not the closed-tab study's other feature, which stays.
        XCTAssertFalse(ChromiumLaunchArguments.disabledEngineFeatureNames.contains("TrackEmptyRendererProcessesForReuse"))
        // The Safe Browsing lists kept on the Mac are not touched by the private-session ruling.
        XCTAssertFalse(ChromiumLaunchArguments.disabledEngineFeatureNames.contains("SafeBrowsingHashPrefixRealTimeLookups"))
    }

    /// Security NA-01 (security/NA-01-no-ai-engine-features.md): Darni ships no AI, so the engine's
    /// AI features are in the last `--disable-features` of every launch (Chromium keeps the last
    /// one): the shipped one, a release verification launch and a development one, the bench and
    /// the self-test (whose own `--disable-features` replaces the launch's), whatever argv carried.
    /// None is turned on anywhere, and `OptimizationHints` stays on.
    func testEveryLaunchTurnsOffTheEnginesAIFeatures() throws {
        let names = ChromiumLaunchArguments.noAIEngineFeatureNames
        XCTAssertEqual(names.count, 55, "security's list has 55 names (45, NA-04's two on-device Web Speech, the 12-05 addendum's six, "
                       + "ContextualTasksSidePanel; at Chromium 160 Compose became ComposeEligible, OnDeviceModelBackgroundDownload "
                       + "left with its code, DevToolsUseGcaApi and AutofillAiWalletPrivatePasses came)")
        // Chromium 160 removed these two features: a name the tree lacks turns nothing off.
        XCTAssertFalse(names.contains("Compose") || names.contains("OnDeviceModelBackgroundDownload"))
        XCTAssertTrue(names.contains("ComposeEligible"), "Compose's switch since Chromium 160")
        XCTAssertEqual(Set(names).count, names.count, "a name is listed twice")
        let off = ChromiumLaunchArguments.disabledEngineFeatureNames
        XCTAssertEqual(Set(off).count, off.count, "a name is turned off twice")
        XCTAssertFalse(off.contains("OptimizationHints"))
        for isShipped in [true, false] {
            XCTAssertTrue(Set(names).isSubset(of: ChromiumLaunchArguments.disabledEngineFeatureNames(isShipped: isShipped)))
        }
        let on = ChromiumLaunchArguments.persistedProfileFeatureNames + ChromiumLaunchArguments.enabledEngineFeatureNames
        XCTAssertTrue(Set(names).isDisjoint(with: on), "an AI feature is turned on")
        for argv in [["ReArc"], ["ReArc", "--disable-features=Other"], ["ReArc", "--disable-features=Glic,AIPromptAPI"]] {
            for (isRelease, isShipped) in [(false, false), (true, false), (true, true)] {
                let launch = ChromiumLaunchArguments.engineArguments(argv, defaultUserDataDir: { "/data" },
                                                                     keychain: .system, isRelease: isRelease, isShipped: isShipped)
                for arguments in [launch, ChromiumLaunchArguments.benchArguments(launch), ChromiumLaunchArguments.selfTestArguments(launch)] {
                    let last = try XCTUnwrap(arguments.last { $0.hasPrefix("--disable-features=") })
                    let features = Set(last.dropFirst("--disable-features=".count).split(separator: ",").map { String($0.split(separator: "<")[0]) })
                    let missing = names.filter { !features.contains($0) }
                    XCTAssertEqual(missing, [], "argv \(argv), release \(isRelease), shipped \(isShipped)")
                    if let enabled = arguments.last(where: { $0.hasPrefix("--enable-features=") }) {
                        let turnedOn = Set(enabled.dropFirst("--enable-features=".count).split(separator: ",").map { String($0.split(separator: "<")[0]) })
                        XCTAssertTrue(turnedOn.isDisjoint(with: names), "argv \(argv), release \(isRelease): \(enabled)")
                    }
                }
            }
        }
    }

    /// Security NA-01 addendum (12-05): with `Glic` and `ContextualTasks` off, the engine still
    /// loaded the "Gemini in Chrome" and "Contextual Tasks" component extensions into every
    /// profile, because each is gated only by its private extension API's feature, and Settings
    /// still had "AI in Chrome" (`SkillsEnabled`, `GoogleSearchAiModeWorkspace`), and Google
    /// requests carried a contextual-tasks capability header (`ContextualTasksRearchitecture`).
    /// All six are in the AI list and off in every launch, whatever argv carried, and no Gemini, Glic,
    /// contextual-tasks, skills, AI Mode or actor name is turned on. New ones in the tree at a pin
    /// fail the engine-side guard, `engine/scripts/check_disabled_features_exist.py` (release.sh).
    func testEveryLaunchTurnsOffTheAIComponentExtensionsAndSettingsPage() throws {
        let gates = ["ApiGlicPrivate", "ApiContextualTasksPrivate", "ApiContextualTasksPrivateAba",
                     "SkillsEnabled", "GoogleSearchAiModeWorkspace", "ContextualTasksRearchitecture",
                     // It sent chrome://contextual-tasks to Google's AI Mode (12-05 next-nightly review).
                     "ContextualTasksSidePanel"]
        XCTAssertTrue(Set(gates).isSubset(of: ChromiumLaunchArguments.noAIEngineFeatureNames))
        let on = ChromiumLaunchArguments.persistedProfileFeatureNames + ChromiumLaunchArguments.enabledEngineFeatureNames
        for name in on {
            let isAI = ["Glic", "Gemini", "ContextualTasks", "Skills", "AiMode", "Actor"].contains { name.contains($0) }
            XCTAssertFalse(isAI, "\(name) is turned on")
        }
        for argv in [["ReArc"], ["ReArc", "--enable-features=ApiGlicPrivate,ApiContextualTasksPrivate,SkillsEnabled"]] {
            for (isRelease, isShipped) in [(false, false), (true, false), (true, true)] {
                let launch = ChromiumLaunchArguments.engineArguments(argv, defaultUserDataDir: { "/data" },
                                                                     keychain: .system, isRelease: isRelease, isShipped: isShipped)
                for arguments in [launch, ChromiumLaunchArguments.benchArguments(launch), ChromiumLaunchArguments.selfTestArguments(launch)] {
                    let last = try XCTUnwrap(arguments.last { $0.hasPrefix("--disable-features=") })
                    let off = Set(last.dropFirst("--disable-features=".count).split(separator: ",").map { String($0.split(separator: "<")[0]) })
                    XCTAssertEqual(gates.filter { !off.contains($0) }, [], "argv \(argv), release \(isRelease), shipped \(isShipped)")
                    let enabled = arguments.last { $0.hasPrefix("--enable-features=") } ?? ""
                    let turnedOn = Set(enabled.dropFirst("--enable-features=".count).split(separator: ",").map { String($0.split(separator: "<")[0]) })
                    XCTAssertTrue(turnedOn.isDisjoint(with: gates), "argv \(argv): \(enabled)")
                }
            }
        }
    }

    /// Chromium 159 refuses fullscreen to a tab whose view has no focus
    /// (`SuppressFullscreenFromUnfocusedView`, stable in 159; Chrome parity, security PIN-159
    /// addendum 9). No Darni launch turns it off: not the shipped one, not a release or development
    /// one, not the bench or the self-test (whose own `--disable-features` replaces the launch's),
    /// and not a `--disable-features` naming it that argv carried (Chromium keeps the last one, the
    /// launch's own).
    func testNoLaunchTurnsOffTheFullscreenFocusRule() throws {
        let rule = "SuppressFullscreenFromUnfocusedView"
        for isShipped in [true, false] {
            XCTAssertFalse(ChromiumLaunchArguments.disabledEngineFeatureNames(isShipped: isShipped).contains(rule))
        }
        XCTAssertFalse(ChromiumLaunchArguments.enabledEngineFeatureNames.contains(rule))
        XCTAssertFalse(ChromiumLaunchArguments.selfTestAutofillFocusSwitch.contains(rule))
        XCTAssertFalse(ChromiumLaunchArguments.selfTestFreezeSwitch.contains(rule))
        for argv in [["ReArc"], ["ReArc", "--disable-features=\(rule)"], ["ReArc", "--disable-features=Other,\(rule)"]] {
            for (isRelease, isShipped) in [(false, false), (true, false), (true, true)] {
                let launch = ChromiumLaunchArguments.engineArguments(argv, defaultUserDataDir: { "/data" },
                                                                     keychain: .system, isRelease: isRelease, isShipped: isShipped)
                for arguments in [launch, ChromiumLaunchArguments.benchArguments(launch), ChromiumLaunchArguments.selfTestArguments(launch)] {
                    let last = try XCTUnwrap(arguments.last { $0.hasPrefix("--disable-features=") })
                    let features = last.dropFirst("--disable-features=".count).split(separator: ",").map { String($0.split(separator: "<")[0]) }
                    XCTAssertFalse(features.contains(rule), "argv \(argv), release \(isRelease), shipped \(isShipped): \(last)")
                }
            }
        }
    }

    /// Chromium 159's testing config turns on `RemoveOldDownloadsFromHistory`, which deletes every
    /// finished download older than 90 days from the history. Darni keeps the whole download
    /// history, so every launch turns it off, in the one `--disable-features` Chromium keeps.
    func testNoLaunchDeletesOldDownloadsFromTheHistory() throws {
        XCTAssertTrue(ChromiumLaunchArguments.disabledEngineFeatureNames.contains("RemoveOldDownloadsFromHistory"))
        for (isRelease, isShipped) in [(false, false), (true, false), (true, true)] {
            let launch = ChromiumLaunchArguments.engineArguments(["ReArc", "--disable-features=Other"], defaultUserDataDir: { "/data" },
                                                                 keychain: .system, isRelease: isRelease, isShipped: isShipped)
            for arguments in [launch, ChromiumLaunchArguments.benchArguments(launch), ChromiumLaunchArguments.selfTestArguments(launch)] {
                let last = try XCTUnwrap(arguments.last { $0.hasPrefix("--disable-features=") })
                let features = last.dropFirst("--disable-features=".count).split(separator: ",").map(String.init)
                XCTAssertTrue(features.contains("RemoveOldDownloadsFromHistory"), "release \(isRelease), shipped \(isShipped): \(last)")
                XCTAssertFalse(arguments.contains { $0.hasPrefix("--enable-features=") && $0.contains("RemoveOldDownloadsFromHistory") })
            }
        }
    }

    /// Chromium 159 has an extension API for Chrome's own split tabs (`tabs.createSplit`,
    /// `tabs.unsplit`, `splitWithTabId`), on by default behind `ApiTabsSplitView`. An extension
    /// can't make or end a Darni split: every launch, shipped or not, turns the feature off, in
    /// the one `--disable-features` Chromium keeps, and nothing turns it on (security,
    /// PRE-splits-in-tab-groups, 2026-12-03).
    func testNoLaunchGivesExtensionsTheSplitTabsAPI() throws {
        XCTAssertTrue(ChromiumLaunchArguments.disabledEngineFeatureNames.contains("ApiTabsSplitView"))
        for isShipped in [true, false] {
            XCTAssertTrue(ChromiumLaunchArguments.disabledEngineFeatureNames(isShipped: isShipped).contains("ApiTabsSplitView"))
            XCTAssertTrue(ChromiumLaunchArguments.disabledEngineFeatures(isShipped: isShipped).split(separator: ",").contains("ApiTabsSplitView"))
        }
        for (isRelease, isShipped) in [(false, false), (true, false), (true, true)] {
            // Whatever the launch was given: another off list, or an attempt to turn the feature on.
            for given in [["ReArc"], ["ReArc", "--disable-features=Other"], ["ReArc", "--enable-features=ApiTabsSplitView"]] {
                let launch = ChromiumLaunchArguments.engineArguments(given, defaultUserDataDir: { "/data" },
                                                                     keychain: .system, isRelease: isRelease, isShipped: isShipped)
                for arguments in [launch, ChromiumLaunchArguments.benchArguments(launch), ChromiumLaunchArguments.selfTestArguments(launch)] {
                    let last = try XCTUnwrap(arguments.last { $0.hasPrefix("--disable-features=") })
                    let features = last.dropFirst("--disable-features=".count).split(separator: ",").map(String.init)
                    XCTAssertTrue(features.contains("ApiTabsSplitView"), "release \(isRelease), shipped \(isShipped): \(last)")
                    // Chromium's rule: a feature named in both lists is off (`--disable-features` wins).
                    if given.count == 1 || given[1].hasPrefix("--disable") {
                        XCTAssertFalse(arguments.contains { $0.hasPrefix("--enable-features=") && $0.contains("ApiTabsSplitView") })
                    }
                }
            }
        }
    }

    /// Chromium 159's testing config turns on `TriggerNetworkDataMigration` on the Mac: a one-way
    /// move of each profile's cookies and other network files into a `Network` folder. Every
    /// launch turns it off, so a profile keeps the layout every release so far uses.
    func testNoLaunchMovesAProfilesNetworkFiles() throws {
        XCTAssertTrue(ChromiumLaunchArguments.disabledEngineFeatureNames.contains("TriggerNetworkDataMigration"))
        for (isRelease, isShipped) in [(false, false), (true, false), (true, true)] {
            let launch = ChromiumLaunchArguments.engineArguments(["ReArc", "--disable-features=Other"], defaultUserDataDir: { "/data" },
                                                                 keychain: .system, isRelease: isRelease, isShipped: isShipped)
            for arguments in [launch, ChromiumLaunchArguments.benchArguments(launch), ChromiumLaunchArguments.selfTestArguments(launch)] {
                let last = try XCTUnwrap(arguments.last { $0.hasPrefix("--disable-features=") })
                let features = last.dropFirst("--disable-features=".count).split(separator: ",").map(String.init)
                XCTAssertTrue(features.contains("TriggerNetworkDataMigration"), "release \(isRelease), shipped \(isShipped): \(last)")
                XCTAssertFalse(arguments.contains { $0.hasPrefix("--enable-features=") && $0.contains("TriggerNetworkDataMigration") })
            }
        }
    }

    /// Chromium 158 and later keep the Safe Storage key ("v10") only on the engine's default data
    /// folder. The shipped app runs there and leaves that protection on. A bundle that is not
    /// shipped runs on throwaway folders, where the protection would make the previous release's
    /// cookies unreadable and its own unreadable to the previous release, so it turns it off.
    func testOnlyABundleThatIsNotShippedTurnsTheDataFolderKeyProtectionOff() throws {
        let name = "KeychainKeyProviderUserDataDirProtection"
        XCTAssertFalse(ChromiumLaunchArguments.disabledEngineFeatureNames(isShipped: true).contains(name))
        XCTAssertTrue(ChromiumLaunchArguments.disabledEngineFeatureNames(isShipped: false).contains(name))
        for (isRelease, isShipped) in [(false, false), (true, false), (true, true)] {
            let launch = ChromiumLaunchArguments.engineArguments(["ReArc", "--disable-features=" + name], defaultUserDataDir: { "/data" },
                                                                 keychain: .system, isRelease: isRelease, isShipped: isShipped)
            let last = try XCTUnwrap(launch.last { $0.hasPrefix("--disable-features=") })
            XCTAssertEqual(last.contains(name), !isShipped, "release \(isRelease), shipped \(isShipped): \(last)")
        }
        // The self-test's own --disable-features replaces the launch's and is never shipped.
        XCTAssertTrue(ChromiumLaunchArguments.selfTestAutofillFocusSwitch.contains(name))
    }

    /// "Shipped" is read from the bundle's signed Info.plist and nothing else: `ReArcRelease`
    /// without `ReArcReleaseVerification`. No argument or environment variable makes a shipped
    /// bundle turn the protection off, and the launch log line shows what the engine got.
    func testShippedIsTheSignedInfoPlistAloneAndTheLogShowsTheArgv() throws {
        let name = "KeychainKeyProviderUserDataDirProtection"
        XCTAssertTrue(ShippedBuild.isShipped(infoDictionary: [ShippedBuild.releaseKey: true]))
        XCTAssertFalse(ShippedBuild.isShipped(infoDictionary: [ShippedBuild.releaseKey: true, ShippedBuild.verificationKey: true]))
        XCTAssertFalse(ShippedBuild.isShipped(infoDictionary: [ShippedBuild.verificationKey: true]))
        XCTAssertFalse(ShippedBuild.isShipped(infoDictionary: [:]))
        XCTAssertFalse(ShippedBuild.isShipped(infoDictionary: nil))
        // Not truthy strings or numbers: the key as release.sh writes it, a boolean.
        XCTAssertFalse(ShippedBuild.isShipped(infoDictionary: [ShippedBuild.releaseKey: "YES"]))
        XCTAssertTrue(ShippedBuild.isShipped(infoDictionary: [ShippedBuild.releaseKey: true, ShippedBuild.verificationKey: "true"]))

        // A shipped bundle: whatever its own argv says, the engine's argv has no such disable.
        let hostile = ["ReArc", "--disable-features=" + name, "--rearc-selftest", "--rearc-release-verification",
                       "--enable-features=Other", "--user-data-dir=/tmp/elsewhere"]
        let support = URL(fileURLWithPath: "/Users/someone/Library/Application Support", isDirectory: true)
        let info: [String: Any] = [ChromiumLaunchArguments.productDirNameInfoKey: ChromiumLaunchArguments.productDirName]
        let engineDefault = try XCTUnwrap(ChromiumLaunchArguments.engineDefaultUserDataDir(infoDictionary: info, applicationSupport: support))
        let shipped = ChromiumLaunchArguments.argumentsForEngine(
            ChromiumLaunchArguments.engineArguments(hostile, defaultUserDataDir: { engineDefault.path }, keychain: .system,
                                                    isRelease: true, isShipped: true),
            engineDefaultUserDataDir: engineDefault)
        XCTAssertFalse(shipped.contains { $0.contains(name) }, "\(shipped)")
        XCTAssertFalse(shipped.contains { $0.hasPrefix("--user-data-dir") }, "\(shipped)")
        let shippedLine = ChromiumLaunchArguments.launchLogLine(engineArguments: shipped)
        XCTAssertEqual(shippedLine, "engine launch: data folder the engine's default (not named); "
            + ChromiumLaunchArguments.enabledEngineFeatures + "; " + ChromiumLaunchArguments.disabledEngineFeatures(isShipped: true)
            + "; other switches: --disable-stack-profiler")
        XCTAssertFalse(shippedLine.contains(name))

        // The bundle release.sh is verifying, on a throwaway folder: the disable is there and the log says so.
        let verifying = ChromiumLaunchArguments.argumentsForEngine(
            ChromiumLaunchArguments.engineArguments(["ReArc", "--user-data-dir=/tmp/rearc-upgrade.1/Chromium"], defaultUserDataDir: { "/unused" },
                                                    keychain: .system, isRelease: true, isShipped: false),
            engineDefaultUserDataDir: engineDefault)
        let verifyingLine = ChromiumLaunchArguments.launchLogLine(engineArguments: verifying)
        XCTAssertTrue(verifyingLine.hasPrefix("engine launch: data folder named by --user-data-dir; "), verifyingLine)
        XCTAssertTrue(verifyingLine.contains(name), verifyingLine)
        // A value never reaches the line: only the switch's name.
        XCTAssertFalse(verifyingLine.contains("/tmp/rearc-upgrade.1"), verifyingLine)
        XCTAssertTrue(verifyingLine.hasSuffix("other switches: --user-data-dir --disable-stack-profiler"), verifyingLine)
    }

    /// The engine's default data folder is Darni's own (the bundle's CrProductDirName), and the
    /// engine is not told a folder when it is that one: it compares a named folder with its
    /// default after resolving symbolic links in the first only.
    func testTheEnginesOwnDefaultDataFolderIsNotNamedToIt() throws {
        let support = URL(fileURLWithPath: "/Users/someone/Library/Application Support", isDirectory: true)
        let info: [String: Any] = [ChromiumLaunchArguments.productDirNameInfoKey: ChromiumLaunchArguments.productDirName]
        let engineDefault = try XCTUnwrap(ChromiumLaunchArguments.engineDefaultUserDataDir(infoDictionary: info, applicationSupport: support))
        XCTAssertEqual(engineDefault.path, "/Users/someone/Library/Application Support/ReArc/Chromium")
        // The shell's own engine folder is that folder: ShellDataLocation's root, then "Chromium".
        XCTAssertEqual(ChromiumLaunchArguments.productDirName,
                       ShellDataLocation.defaultRoot.lastPathComponent + "/Chromium")
        XCTAssertNil(ChromiumLaunchArguments.engineDefaultUserDataDir(infoDictionary: [:], applicationSupport: support))
        XCTAssertNil(ChromiumLaunchArguments.engineDefaultUserDataDir(infoDictionary: [ChromiumLaunchArguments.productDirNameInfoKey: ""],
                                                                       applicationSupport: support))
        XCTAssertNil(ChromiumLaunchArguments.engineDefaultUserDataDir(infoDictionary: nil, applicationSupport: support))

        let features = [ChromiumLaunchArguments.enabledEngineFeatures, ChromiumLaunchArguments.disabledEngineFeatures]
        let own = "--user-data-dir=/Users/someone/Library/Application Support/ReArc/Chromium"
        XCTAssertEqual(ChromiumLaunchArguments.argumentsForEngine(["ReArc", own] + features, engineDefaultUserDataDir: engineDefault),
                       ["ReArc"] + features)
        // A trailing slash or a "." names the same folder.
        XCTAssertEqual(ChromiumLaunchArguments.argumentsForEngine(["ReArc", own + "/"], engineDefaultUserDataDir: engineDefault), ["ReArc"])
        XCTAssertEqual(ChromiumLaunchArguments.argumentsForEngine(["ReArc", own + "/./"], engineDefaultUserDataDir: engineDefault), ["ReArc"])
        // Chromium takes the last: when that is the default, an earlier one must not become it.
        XCTAssertEqual(ChromiumLaunchArguments.argumentsForEngine(["ReArc", "--user-data-dir=/tmp/x", own], engineDefaultUserDataDir: engineDefault),
                       ["ReArc"])
        // Any other folder is named as before: a throwaway profile, the self-test's, a folder inside or beside the default.
        for other in ["/tmp/rearc-selftest-1", "/Users/someone/Library/Application Support/ReArc/Chromium/Default",
                      "/Users/someone/Library/Application Support/ReArc", "/Users/someone/Library/Application Support/Chromium",
                      "/Users/someone/Library/Application Support/rearc/chromium"] {
            let arguments = ["ReArc", own, "--user-data-dir=" + other]
            XCTAssertEqual(ChromiumLaunchArguments.argumentsForEngine(arguments, engineDefaultUserDataDir: engineDefault), arguments, other)
        }
        // A bundle without the key (an engine before Chromium 159's bundle script) names its folder as before.
        XCTAssertEqual(ChromiumLaunchArguments.argumentsForEngine(["ReArc", own], engineDefaultUserDataDir: nil), ["ReArc", own])
        XCTAssertEqual(ChromiumLaunchArguments.argumentsForEngine(["ReArc"], engineDefaultUserDataDir: engineDefault), ["ReArc"])
        // The shell still knows the folder: it reads it from its own arguments, which keep the switch.
        XCTAssertEqual(ChromiumLaunchArguments.userDataDir(in: ["ReArc", own]), "/Users/someone/Library/Application Support/ReArc/Chromium")
    }

    /// The bundle script writes the key the shell reads, with the value the shell expects.
    func testTheBundleScriptNamesTheEnginesDataFolder() throws {
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("scripts/bundle-chromium.sh")
        let text = try String(contentsOf: script, encoding: .utf8)
        XCTAssertTrue(text.contains("plutil -replace \(ChromiumLaunchArguments.productDirNameInfoKey) -string \"\(ChromiumLaunchArguments.productDirName)\" \"$PLIST\""))
    }

    /// Chromium 156 lets a page call `getDisplayMedia` with no click or key press, so a page could
    /// put the sharing sheet up unasked. Every launch turns on the engine feature that makes it need
    /// one (the self-test's screen-sharing step checks the engine refuses such a request), in the
    /// one `--enable-features` Chromium keeps, after anything argv carried, and next to the
    /// profile features that must stay on.
    func testAPageCanAskToShareTheScreenOnlyAfterAClick() throws {
        XCTAssertEqual(ChromiumLaunchArguments.enabledEngineFeatures,
                       "--enable-features=PrepopulatedEnginesMigration,ApplySearchEngineTypeMigration,GetDisplayMediaRequiresUserActivation,"
                           + "DisallowLegacyPrefMacFallback,CompressionDictionaryTransportRequireKnownRootCert")
        for (isRelease, isShipped) in [(false, false), (true, false), (true, true)] {
            let launch = ChromiumLaunchArguments.engineArguments(["ReArc", "--enable-features=Other"], defaultUserDataDir: { "/data" },
                                                                 keychain: .system, isRelease: isRelease, isShipped: isShipped)
            for arguments in [launch, ChromiumLaunchArguments.benchArguments(launch), ChromiumLaunchArguments.selfTestArguments(launch)] {
                let last = try XCTUnwrap(arguments.last { $0.hasPrefix("--enable-features=") })
                let features = last.dropFirst("--enable-features=".count).split(separator: ",").map(String.init)
                XCTAssertTrue(features.contains("GetDisplayMediaRequiresUserActivation"), "release \(isRelease), shipped \(isShipped): \(last)")
                XCTAssertTrue(features.contains("PrepopulatedEnginesMigration") && features.contains("ApplySearchEngineTypeMigration"))
                let disabled = arguments.last { $0.hasPrefix("--disable-features=") } ?? ""
                XCTAssertFalse(disabled.contains("GetDisplayMediaRequiresUserActivation"))
            }
        }
    }

    /// The testing config turns on `PreemptiveSodaDownload`: a new profile then fetches the speech
    /// recognition library and a language pack (about 440 MB with the component cache) a few
    /// seconds after its first start, for a Live Caption nobody asked for. The performance check
    /// of 1164 measured the fetch as idle CPU (2026-11-22). Every launch turns it off, in the
    /// one `--disable-features` Chromium keeps.
    func testNoLaunchFetchesSpeechModelsNobodyAskedFor() throws {
        XCTAssertTrue(ChromiumLaunchArguments.disabledEngineFeatureNames.contains("PreemptiveSodaDownload"))
        for (isRelease, isShipped) in [(false, false), (true, false), (true, true)] {
            let launch = ChromiumLaunchArguments.engineArguments(["ReArc", "--disable-features=Other"], defaultUserDataDir: { "/data" },
                                                                 keychain: .system, isRelease: isRelease, isShipped: isShipped)
            for arguments in [launch, ChromiumLaunchArguments.benchArguments(launch), ChromiumLaunchArguments.selfTestArguments(launch)] {
                let last = try XCTUnwrap(arguments.last { $0.hasPrefix("--disable-features=") })
                let features = last.dropFirst("--disable-features=".count).split(separator: ",").map(String.init)
                XCTAssertTrue(features.contains("PreemptiveSodaDownload"), "release \(isRelease), shipped \(isShipped): \(last)")
                // Nothing turns it back on: an --enable-features naming it would win over the testing config's own.
                XCTAssertFalse(arguments.contains { $0.hasPrefix("--enable-features=") && $0.contains("PreemptiveSodaDownload") })
            }
        }
    }

    /// Chromium 156 asks Google at every profile start whether the person may use AI Mode
    /// (`AimEligibilityService`, `/async/folae`, with their google.com cookies), and again on a
    /// visit to an AI Mode address. Darni ships no AI: every launch turns both features off in
    /// the one `--disable-features` Chromium keeps, the self-test's own included (it replaces
    /// the launch's). The engine side is `shell/scripts/check-aim-eligibility-egress.sh`.
    func testNoLaunchAsksGoogleWhetherAIModeIsAvailable() throws {
        let names = ["AimEnabled", "AimUrlNavigationFetchEnabled"]
        XCTAssertTrue(Set(ChromiumLaunchArguments.disabledEngineFeatureNames).isSuperset(of: names))
        for (isRelease, isShipped) in [(false, false), (true, false), (true, true)] {
            // What argv carried does not count: a shipped launch drops it, and the launch's own list comes last.
            let launch = ChromiumLaunchArguments.engineArguments(["ReArc", "--disable-features=Other", "--enable-features=AimEnabled"],
                                                                 defaultUserDataDir: { "/data" }, keychain: .system,
                                                                 isRelease: isRelease, isShipped: isShipped)
            let selfTest = ChromiumLaunchArguments.selfTestArguments(launch, extensionDirs: ["/tmp/a"])
            for (kind, arguments) in [("launch", launch), ("bench", ChromiumLaunchArguments.benchArguments(launch)),
                                      ("self-test", ChromiumLaunchArguments.selfTestArguments(launch)), ("self-test with extensions", selfTest)] {
                let last = try XCTUnwrap(arguments.last { $0.hasPrefix("--disable-features=") })
                let features = Set(last.dropFirst("--disable-features=".count).split(separator: ",").map(String.init))
                XCTAssertTrue(features.isSuperset(of: names), "\(kind), release \(isRelease), shipped \(isShipped): \(last)")
                // Nothing turns either back on: Chromium lets --enable-features lose to --disable-features
                // for the same name, but the last --enable-features must not name them at all.
                let enabled = arguments.last { $0.hasPrefix("--enable-features=") } ?? ""
                XCTAssertFalse(names.contains { enabled.contains($0) }, "\(kind), release \(isRelease), shipped \(isShipped): \(enabled)")
            }
        }
        // The self-test's own switch is built apart from the launch's: it names both too.
        XCTAssertTrue(names.allSatisfy { ChromiumLaunchArguments.selfTestAutofillFocusSwitch.contains($0) })
    }

    /// Security EG-02 (security/RC-2026.1214-160-nightly.md, 2026-12-13): Chromium's Autofill told
    /// Google's server the signature of every form a page showed (`autofill_query` to
    /// content-autofill.googleapis.com, and `autofill_upload` after a submit). One feature gates
    /// both, `AutofillServerCommunication`: it is in the last `--disable-features` of every
    /// launch (shipped, verification and development, the bench, and the self-test, whose own
    /// switch replaces the launch's), whatever argv carried, and no `--enable-features` names
    /// it. Local autofill is not turned off with it. The engine side is
    /// `shell/scripts/check-autofill-server-egress.py` and `engine/tests/run_c_abi.py autofill_local`.
    func testNoLaunchTellsGooglesAutofillServerWhichFormsAPageHas() throws {
        let feature = "AutofillServerCommunication"
        for isShipped in [true, false] {
            XCTAssertTrue(ChromiumLaunchArguments.disabledEngineFeatureNames(isShipped: isShipped).contains(feature))
        }
        XCTAssertFalse((ChromiumLaunchArguments.persistedProfileFeatureNames + ChromiumLaunchArguments.enabledEngineFeatureNames).contains(feature))
        for argv in [["ReArc"], ["ReArc", "--disable-features=Other"], ["ReArc", "--enable-features=\(feature)"],
                     ["ReArc", "--enable-features=\(feature):autofill-server-url/https%3A%2F%2Fexample.com%2F"],
                     ["ReArc", "--autofill-server-url=https://example.com/", "--autofill-api-key=key"]] {
            for (isRelease, isShipped) in [(false, false), (true, false), (true, true)] {
                let launch = ChromiumLaunchArguments.engineArguments(argv, defaultUserDataDir: { "/data" },
                                                                     keychain: .system, isRelease: isRelease, isShipped: isShipped)
                for (kind, arguments) in [("launch", launch), ("bench", ChromiumLaunchArguments.benchArguments(launch)),
                                          ("self-test", ChromiumLaunchArguments.selfTestArguments(launch)),
                                          ("self-test with extensions", ChromiumLaunchArguments.selfTestArguments(launch, extensionDirs: ["/tmp/a"]))] {
                    let last = try XCTUnwrap(arguments.last { $0.hasPrefix("--disable-features=") })
                    let off = last.dropFirst("--disable-features=".count).split(separator: ",").map(String.init)
                    XCTAssertTrue(off.contains(feature), "\(kind): argv \(argv), release \(isRelease), shipped \(isShipped): \(last)")
                    let on = try XCTUnwrap(arguments.last { $0.hasPrefix("--enable-features=") })
                    XCTAssertFalse(on.contains(feature), "\(kind): argv \(argv), release \(isRelease), shipped \(isShipped): \(on)")
                }
                // A release launch takes no Autofill server address or key from argv.
                if isRelease {
                    XCTAssertFalse(launch.contains { $0.contains("autofill-server-url") || $0.hasPrefix("--autofill-api-key") }, "\(launch)")
                }
            }
        }
        // Only the server is off. The Autofill names in the off list are these six, each with its
        // own ruling; a seventh is looked at for what it does to filling from the Mac's own data
        // (engine/tests/run_c_abi.py autofill_local shows that filling with the list as it is).
        let autofillNames = ChromiumLaunchArguments.disabledEngineFeatureNames(isShipped: false).filter { $0.hasPrefix("Autofill") }
        XCTAssertEqual(Set(autofillNames), ["AutofillAmbientAutofill", "AutofillOnTypingIgnoresAutocompleteOff", "AutofillShowGmailOtpSuggestions",
                                            "AutofillOtpCoordinator", "AutofillAiWalletPrivatePasses", feature])
    }

    /// Security EG-04 (security/PRE-drm-widevine.md, addendum 2026-12-14): Chromium's
    /// `SearchEnginePreconnector` opened a connection to the default search engine about 5 s after
    /// a profile started and again while Darni was in use, before the person searched (traffic
    /// annotation `search_engine_preconnect`). One feature gates it, `PreconnectToSearch`: it is
    /// in the last `--disable-features` of every launch (shipped, verification and development,
    /// the bench, and the self-test, whose own switch replaces the launch's), whatever argv
    /// carried, and no `--enable-features` names it. The engine side is
    /// `shell/scripts/check-search-preconnect-egress.py`.
    func testNoLaunchConnectsToTheSearchEngineBeforeASearch() throws {
        let feature = "PreconnectToSearch"
        XCTAssertTrue(ChromiumLaunchArguments.disabledEngineFeatureNames.contains(feature), "the shipped list itself, not only the unshipped one")
        for isShipped in [true, false] {
            XCTAssertTrue(ChromiumLaunchArguments.disabledEngineFeatureNames(isShipped: isShipped).contains(feature))
        }
        XCTAssertFalse((ChromiumLaunchArguments.persistedProfileFeatureNames + ChromiumLaunchArguments.enabledEngineFeatureNames).contains(feature))
        for argv in [["ReArc"], ["ReArc", "--disable-features=Other"], ["ReArc", "--enable-features=\(feature)"],
                     ["ReArc", "--enable-features=\(feature):startup_delay_ms/0/skip_in_background/false"]] {
            for (isRelease, isShipped) in [(false, false), (true, false), (true, true)] {
                let launch = ChromiumLaunchArguments.engineArguments(argv, defaultUserDataDir: { "/data" },
                                                                     keychain: .system, isRelease: isRelease, isShipped: isShipped)
                for (kind, arguments) in [("launch", launch), ("bench", ChromiumLaunchArguments.benchArguments(launch)),
                                          ("self-test", ChromiumLaunchArguments.selfTestArguments(launch)),
                                          ("self-test with extensions", ChromiumLaunchArguments.selfTestArguments(launch, extensionDirs: ["/tmp/a"]))] {
                    let last = try XCTUnwrap(arguments.last { $0.hasPrefix("--disable-features=") })
                    let off = last.dropFirst("--disable-features=".count).split(separator: ",").map(String.init)
                    XCTAssertTrue(off.contains(feature), "\(kind): argv \(argv), release \(isRelease), shipped \(isShipped): \(last)")
                    let on = try XCTUnwrap(arguments.last { $0.hasPrefix("--enable-features=") })
                    XCTAssertFalse(on.contains(feature), "\(kind): argv \(argv), release \(isRelease), shipped \(isShipped): \(on)")
                }
            }
        }
        // The search engine's other ahead-of-time paths, each with its own ruling: the 160 bump's
        // three, and EG-04's second lock, the refresh of the search engine's device-bound
        // sessions that rides on the preconnector (its "sticky" mode does not ask the feature).
        for name in ["Prewarm", "PrewarmPageLoadAndTabSwitchAfterPaintTrigger", "SearchEnginePrewarmDictionaryOnPreconnect",
                     "DeviceBoundSessionsDsePrewarmer"] {
            XCTAssertTrue(ChromiumLaunchArguments.disabledEngineFeatureNames.contains(name), name)
            XCTAssertFalse((ChromiumLaunchArguments.persistedProfileFeatureNames + ChromiumLaunchArguments.enabledEngineFeatureNames).contains(name), name)
        }
    }

    /// The self-test adds its own `--disable-features` after the launch's, which replaces it
    /// (Chromium keeps the last), so it must carry every feature ReArc turns off.
    func testTheSelfTestKeepsTheEngineFeaturesOff() throws {
        for (isRelease, isShipped) in [(false, false), (true, false)] {
            let launch = ChromiumLaunchArguments.engineArguments(["ReArc"], defaultUserDataDir: { "/data" }, keychain: .system,
                                                                 isRelease: isRelease, isShipped: isShipped)
            let selfTest = ChromiumLaunchArguments.selfTestArguments(launch, extensionDirs: ["/tmp/a"])
            let last = try XCTUnwrap(selfTest.last { $0.hasPrefix("--disable-features=") })
            let features = Set(last.dropFirst("--disable-features=".count).split(separator: ",").map(String.init))
            XCTAssertTrue(features.isSuperset(of: ChromiumLaunchArguments.disabledEngineFeatureNames(isShipped: false)), last)
            XCTAssertTrue(features.contains("RWHVMacHasFocusReturnsFalseForNonKeyWindow"), last)
            XCTAssertTrue(selfTest.contains(ChromiumLaunchArguments.enabledEngineFeatures))
            XCTAssertEqual(ChromiumLaunchArguments.benchArguments(launch).last { $0.hasPrefix("--disable-features=") },
                           ChromiumLaunchArguments.disabledEngineFeatures(isShipped: isShipped), "the bench adds none")
        }
    }

    /// RC-0.1.0-544/602 N-03 (environment): a release engine never sees a TLS key log or an API key override.
    func testReleaseClearsTheEngineEnvironmentOverrides() {
        XCTAssertEqual(Set(ChromiumLaunchArguments.environmentToClear(isRelease: true)),
                       ["SSLKEYLOGFILE", "GOOGLE_API_KEY", "GOOGLE_DEFAULT_CLIENT_ID", "GOOGLE_DEFAULT_CLIENT_SECRET"])
        XCTAssertEqual(ChromiumLaunchArguments.environmentToClear(isRelease: false), [])
    }

    func testShippedIsReleaseWithoutTheVerificationKey() {
        XCTAssertTrue(ShippedBuild.isShipped(infoDictionary: ["ReArcRelease": true]))
        XCTAssertFalse(ShippedBuild.isShipped(infoDictionary: ["ReArcRelease": true, "ReArcReleaseVerification": true]))
        XCTAssertTrue(ShippedBuild.isVerificationBundle(infoDictionary: ["ReArcRelease": true, "ReArcReleaseVerification": true]))
        XCTAssertFalse(ShippedBuild.isVerificationBundle(infoDictionary: ["ReArcReleaseVerification": true]), "only a release bundle")
        XCTAssertFalse(ShippedBuild.isShipped(infoDictionary: [:]))
        XCTAssertFalse(ShippedBuild.current, "the test runner is no shipped bundle")
    }

    func testReleaseIgnoresDiagnosticFlagsUnlessVerificationEnvironmentIsSet() {
        let flags = ["ReArc", "--rearc-selftest", "--rearc-launch-probe=/tmp/probe", "--rearc-bench"]
        let shipped: [String: Any] = ["ReArcRelease": true, "ReArcDefaultEngine": "chromium"]
        let info = shipped.merging(["ReArcReleaseVerification": true]) { $1 }
        for environment in [[:], [EngineLaunchOptions.releaseVerificationEnvironmentKey: "1"]] {
            // RC-0.1.0-602 F-03, T-04: a shipped bundle has no self-test or probe, whatever the environment says.
            let shipping = EngineLaunchOptions.parse(arguments: flags + ["--user-data-dir=/tmp/fresh"], environment: environment,
                                                     infoDictionary: shipped, dataDirRefusal: { _ in nil })
            XCTAssertFalse(shipping.selfTest)
            XCTAssertNil(shipping.launchProbePath)
            XCTAssertNil(shipping.bench)
            XCTAssertNil(shipping.verificationRefusal)
        }
        XCTAssertFalse(EngineLaunchOptions.parse(arguments: flags + ["--user-data-dir=/tmp/fresh"], environment: [:], infoDictionary: info,
                                                 dataDirRefusal: { _ in nil }).selfTest, "the verification bundle still needs the environment")
        let verification = EngineLaunchOptions.parse(arguments: flags + ["--user-data-dir=/tmp/fresh"],
            environment: [EngineLaunchOptions.releaseVerificationEnvironmentKey: "1"], infoDictionary: info,
            dataDirRefusal: { _ in nil })
        XCTAssertNil(verification.verificationRefusal)
        XCTAssertTrue(verification.selfTest)
        XCTAssertEqual(verification.launchProbePath, "/tmp/probe")
        XCTAssertNil(EngineLaunchOptions.parse(arguments: ["ReArc", "--rearc-bench"],
            environment: [EngineLaunchOptions.releaseVerificationEnvironmentKey: "1"], infoDictionary: info).bench)
    }

    /// RC-0.1.0-544 F-03: a release self-test or probe never runs on the user's profile.
    func testReleaseVerificationRefusesAnyDataDirThatIsNotThrowaway() {
        let info: [String: Any] = ["ReArcRelease": true, "ReArcReleaseVerification": true, "ReArcDefaultEngine": "chromium"]
        let environment = [EngineLaunchOptions.releaseVerificationEnvironmentKey: "1"]
        for flag in ["--rearc-selftest", "--rearc-launch-probe=/tmp/probe"] {
            let missing = EngineLaunchOptions.parse(arguments: ["ReArc", flag], environment: environment, infoDictionary: info,
                                                    dataDirRefusal: { _ in XCTFail("no dir to check"); return nil })
            XCTAssertNotNil(missing.verificationRefusal)
            XCTAssertFalse(missing.selfTest)
            XCTAssertNil(missing.launchProbePath)
            var checked: [String] = []
            let used = EngineLaunchOptions.parse(arguments: ["ReArc", flag, "--user-data-dir", "/real"], environment: environment,
                                                 infoDictionary: info, dataDirRefusal: { checked.append($0); return "in use" })
            XCTAssertEqual(checked, ["/real"])
            XCTAssertEqual(used.verificationRefusal?.contains("in use"), true)
            XCTAssertFalse(used.selfTest)
            XCTAssertNil(used.launchProbePath)
        }
        // Development bundles keep their own temp default.
        let dev = EngineLaunchOptions.parse(arguments: ["ReArc", "--rearc-selftest"], environment: [:],
                                            dataDirRefusal: { _ in XCTFail("dev builds are not checked"); return "x" })
        XCTAssertTrue(dev.selfTest)
        XCTAssertNil(dev.verificationRefusal)
    }

    func testThrowawayDataDirIsNewOrEmptyAndOutsideTheShellData() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("rearc-f03-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: base) }
        let root = base.appendingPathComponent("ReArc", isDirectory: true)
        try fm.createDirectory(at: root.appendingPathComponent("Chromium/Default"), withIntermediateDirectories: true)
        let refusal = { ReleaseVerificationDataDir.refusal($0, protectedRoots: [root]) }
        XCTAssertNil(refusal(base.appendingPathComponent("absent").path))
        let empty = base.appendingPathComponent("empty", isDirectory: true)
        try fm.createDirectory(at: empty, withIntermediateDirectories: true)
        XCTAssertNil(refusal(empty.path))
        XCTAssertNotNil(refusal(root.path))
        XCTAssertNotNil(refusal(root.appendingPathComponent("Chromium").path))
        XCTAssertNotNil(refusal(root.appendingPathComponent("Chromium/../Chromium/New").path))
        XCTAssertNotNil(refusal(base.path), "an ancestor of the data dir")
        let link = base.appendingPathComponent("link")
        try fm.createSymbolicLink(at: link, withDestinationURL: root.appendingPathComponent("Chromium"))
        XCTAssertNotNil(refusal(link.path), "a symlink to the real profile")
        let used = base.appendingPathComponent("used", isDirectory: true)
        try fm.createDirectory(at: used, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: used.appendingPathComponent("Local State"))
        XCTAssertNotNil(refusal(used.path), "an existing profile elsewhere")
        let file = base.appendingPathComponent("file")
        try Data().write(to: file)
        XCTAssertNotNil(refusal(file.path))
        XCTAssertNotNil(refusal(""))
    }
}
