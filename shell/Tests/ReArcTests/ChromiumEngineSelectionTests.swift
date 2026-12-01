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
    /// Chromium 159 refuses fullscreen to a tab whose view has no focus
    /// (`SuppressFullscreenFromUnfocusedView`, stable in 159; Chrome parity, security PIN-159
    /// addendum 9). No Darni launch turns it off: not the shipped one, not a release or development
    /// one, not the bench or the self-test (whose own `--disable-features` replaces the launch's),
    /// and not a `--disable-features` naming it that argv carried (Chromium keeps the last one, the
    /// launch's own).
    func testNoLaunchTurnsOffTheFullscreenFocusRule() throws {
        let rule = "SuppressFullscreenFromUnfocusedView"
        XCTAssertFalse(ChromiumLaunchArguments.disabledEngineFeatureNames.contains(rule))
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
        let disabled = ChromiumLaunchArguments.disabledEngineFeatures
        XCTAssertTrue(feature.contains("PrepopulatedEnginesMigration") && feature.contains("ApplySearchEngineTypeMigration"))
        XCTAssertEqual(disabled, "--disable-features=SafeBrowsingLocalListsUseSBv5,LazyBrowserInterfaceBroker,PreemptiveSodaDownload,"
                       + "AimEnabled,AimUrlNavigationFetchEnabled")
        // Development, the bundle release.sh is verifying, and the shipped bundle.
        for (isRelease, isShipped) in [(false, false), (true, false), (true, true)] {
            for argv in [["ReArc"], ["ReArc", "--enable-features=Other", "--disable-features=PrepopulatedEnginesMigration"]] {
                let arguments = ChromiumLaunchArguments.engineArguments(argv, defaultUserDataDir: { "/data" }, keychain: .system,
                                                                       isRelease: isRelease, isShipped: isShipped)
                let mode = "release \(isRelease), shipped \(isShipped), argv \(argv)"
                XCTAssertEqual(Array(arguments.suffix(2)), [feature, disabled], mode)
                XCTAssertEqual(arguments.last { $0.hasPrefix("--disable-features=") }, disabled, "Chromium keeps the last one; \(mode)")
                XCTAssertEqual(Array(arguments.dropLast(2)), ChromiumLaunchArguments.browserArguments(
                    argv, defaultUserDataDir: { "/data" }, keychain: .system, isRelease: isRelease, isShipped: isShipped))
            }
        }
        XCTAssertEqual(Array(ChromiumLaunchArguments.engineArguments(["ReArc"], defaultUserDataDir: { "/d" }, keychain: .devMock,
                                                                     isRelease: false).suffix(2)), [feature, disabled])
    }

    /// Chromium 156 lets a page call `getDisplayMedia` with no click or key press, so a page could
    /// put the sharing sheet up unasked. Every launch turns on the engine feature that makes it need
    /// one (the self-test's screen-sharing step checks the engine refuses such a request), in the
    /// one `--enable-features` Chromium keeps, after anything argv carried, and next to the
    /// profile features that must stay on.
    func testAPageCanAskToShareTheScreenOnlyAfterAClick() throws {
        XCTAssertEqual(ChromiumLaunchArguments.enabledEngineFeatures,
                       "--enable-features=PrepopulatedEnginesMigration,ApplySearchEngineTypeMigration,GetDisplayMediaRequiresUserActivation")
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

    /// The self-test adds its own `--disable-features` after the launch's, which replaces it
    /// (Chromium keeps the last), so it must carry every feature ReArc turns off.
    func testTheSelfTestKeepsTheEngineFeaturesOff() throws {
        for (isRelease, isShipped) in [(false, false), (true, false)] {
            let launch = ChromiumLaunchArguments.engineArguments(["ReArc"], defaultUserDataDir: { "/data" }, keychain: .system,
                                                                 isRelease: isRelease, isShipped: isShipped)
            let selfTest = ChromiumLaunchArguments.selfTestArguments(launch, extensionDirs: ["/tmp/a"])
            let last = try XCTUnwrap(selfTest.last { $0.hasPrefix("--disable-features=") })
            let features = Set(last.dropFirst("--disable-features=".count).split(separator: ",").map(String.init))
            XCTAssertTrue(features.isSuperset(of: ChromiumLaunchArguments.disabledEngineFeatureNames), last)
            XCTAssertTrue(features.contains("RWHVMacHasFocusReturnsFalseForNonKeyWindow"), last)
            XCTAssertTrue(selfTest.contains(ChromiumLaunchArguments.enabledEngineFeatures))
            XCTAssertEqual(ChromiumLaunchArguments.benchArguments(launch).last { $0.hasPrefix("--disable-features=") },
                           ChromiumLaunchArguments.disabledEngineFeatures, "the bench adds none")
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
