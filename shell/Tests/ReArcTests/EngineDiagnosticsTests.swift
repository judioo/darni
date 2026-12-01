import XCTest
@testable import ReArc

/// The engine's diagnostic replies (ABI 1.75 to 1.77, the Chromium 159 move): parsed and judged
/// without an engine. The self-test steps "native messaging folder" and "Safe Browsing on a tab"
/// ask a running engine and judge its replies with the same functions.
final class EngineDiagnosticsTests: XCTestCase {
    private func json(_ text: String) -> Data { Data(text.utf8) }

    // MARK: Native messaging folder (security NM-01)

    func testTheEnginesOwnFolderForNativeHostsIsAccepted() throws {
        let state = try XCTUnwrap(EngineDiagnostics.nativeMessagingState(json: json("""
            {"user_directory":"/data/Chromium/NativeMessagingHosts","system_directory":"/data/Chromium/NativeMessagingHosts","own":true}
            """)))
        XCTAssertEqual(state, .init(userDirectory: "/data/Chromium/NativeMessagingHosts",
                                    systemDirectory: "/data/Chromium/NativeMessagingHosts", own: true, manifest: nil))
        XCTAssertNil(state.problem(userDataDir: URL(fileURLWithPath: "/data/Chromium", isDirectory: true)))
        // A trailing slash on the shell's side names the same folder.
        XCTAssertNil(state.problem(userDataDir: URL(fileURLWithPath: "/data/Chromium/")))
    }

    /// An engine that still reads Chromium's system-wide folder (no fix, or the fix undone).
    func testASystemWideFolderIsAProblem() throws {
        let state = try XCTUnwrap(EngineDiagnostics.nativeMessagingState(json: json("""
            {"user_directory":"/data/Chromium/NativeMessagingHosts",
             "system_directory":"/Library/Application Support/Chromium/NativeMessagingHosts","own":false,"manifest":null}
            """)))
        let problem = try XCTUnwrap(state.problem(userDataDir: URL(fileURLWithPath: "/data/Chromium", isDirectory: true)))
        XCTAssertTrue(problem.contains("/Library/Application Support/Chromium/NativeMessagingHosts"), problem)
        // The engine's word alone is not taken: the two paths must be equal too.
        var claimed = state
        claimed.own = true
        XCTAssertNotNil(claimed.problem(userDataDir: URL(fileURLWithPath: "/data/Chromium", isDirectory: true)))
    }

    /// The engine running on another data folder than the shell named: Chromium's own default,
    /// when the bundle's CrProductDirName and the shell disagree.
    func testAnEngineOnAnotherDataFolderIsAProblem() throws {
        let state = try XCTUnwrap(EngineDiagnostics.nativeMessagingState(json: json("""
            {"user_directory":"/Users/x/Library/Application Support/Chromium/NativeMessagingHosts",
             "system_directory":"/Users/x/Library/Application Support/Chromium/NativeMessagingHosts","own":true}
            """)))
        let problem = try XCTUnwrap(state.problem(userDataDir: URL(fileURLWithPath: "/Users/x/Library/Application Support/ReArc/Chromium")))
        XCTAssertTrue(problem.contains("not /Users/x/Library/Application Support/ReArc/Chromium/NativeMessagingHosts"), problem)
    }

    func testAManifestIsReadAndNullIsNone() throws {
        let found = try XCTUnwrap(EngineDiagnostics.nativeMessagingState(json: json("""
            {"user_directory":"/d/NativeMessagingHosts","system_directory":"/d/NativeMessagingHosts","own":true,
             "manifest":"/d/NativeMessagingHosts/com.example.host.json"}
            """)))
        XCTAssertEqual(found.manifest, "/d/NativeMessagingHosts/com.example.host.json")
        let none = try XCTUnwrap(EngineDiagnostics.nativeMessagingState(json: json("""
            {"user_directory":"/d/NativeMessagingHosts","system_directory":"/d/NativeMessagingHosts","own":true,"manifest":null}
            """)))
        XCTAssertNil(none.manifest)
    }

    func testAReplyThatIsNotTheStateIsRefused() {
        for text in ["", "[]", "{}", #"{"user_directory":"/d","own":true}"#, #"{"user_directory":"","system_directory":"/d","own":true}"#,
                     #"{"user_directory":"/d","system_directory":"/d","own":"yes"}"#, #"{"user_directory":1,"system_directory":"/d","own":true}"#] {
            XCTAssertNil(EngineDiagnostics.nativeMessagingState(json: json(text)), text)
        }
    }

    // MARK: External extensions folder (security EX-01)

    private let dataFolder = URL(fileURLWithPath: "/data/Chromium", isDirectory: true)

    func testASystemProviderInsideTheDataFolderWithNoFileIsAccepted() throws {
        let state = try XCTUnwrap(EngineDiagnostics.externalExtensionsState(json: json("""
            {"user_data_directory":"/data/Chromium","user_directory":"/data/Chromium/External Extensions",
             "system_directory":"/data/Chromium/NoSystemExternalExtensions","own":true,"system_files":[]}
            """)))
        XCTAssertEqual(state, .init(userDataDirectory: "/data/Chromium", userDirectory: "/data/Chromium/External Extensions",
                                    systemDirectory: "/data/Chromium/NoSystemExternalExtensions", own: true, systemFiles: []))
        XCTAssertNil(state.problem(userDataDir: dataFolder))
        XCTAssertNil(state.problem(userDataDir: URL(fileURLWithPath: "/data/Chromium/")))
    }

    /// An engine that still reads Google Chrome's folder (no fix, or the fix undone).
    func testGoogleChromesSystemFolderIsAProblem() throws {
        let state = try XCTUnwrap(EngineDiagnostics.externalExtensionsState(json: json("""
            {"user_data_directory":"/data/Chromium","user_directory":"/data/Chromium/External Extensions",
             "system_directory":"/Library/Application Support/Google/Chrome/External Extensions","own":false,"system_files":[]}
            """)))
        let problem = try XCTUnwrap(state.problem(userDataDir: dataFolder))
        XCTAssertTrue(problem.contains("/Library/Application Support/Google/Chrome/External Extensions"), problem)
        // The engine's word alone is not taken: the folder must be inside the data folder too.
        var claimed = state
        claimed.own = true
        XCTAssertNotNil(claimed.problem(userDataDir: dataFolder))
        // A folder beside the data folder whose name starts the same is not inside it.
        var beside = state
        beside.own = true
        beside.systemDirectory = "/data/Chromium2/NoSystemExternalExtensions"
        XCTAssertNotNil(beside.problem(userDataDir: dataFolder))
    }

    /// The provider's folder exists after all and holds files it would take.
    func testFilesTheSystemProviderWouldTakeAreAProblem() throws {
        let state = try XCTUnwrap(EngineDiagnostics.externalExtensionsState(json: json("""
            {"user_data_directory":"/data/Chromium","user_directory":"/data/Chromium/External Extensions",
             "system_directory":"/data/Chromium/NoSystemExternalExtensions","own":true,
             "system_files":["bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb.json","external_extensions.json"]}
            """)))
        let problem = try XCTUnwrap(state.problem(userDataDir: dataFolder))
        XCTAssertTrue(problem.contains("external_extensions.json"), problem)
    }

    func testAnEngineOnAnotherDataFolderIsAProblemForExternalExtensionsToo() throws {
        let state = try XCTUnwrap(EngineDiagnostics.externalExtensionsState(json: json("""
            {"user_data_directory":"/Users/x/Library/Application Support/Chromium",
             "user_directory":"/Users/x/Library/Application Support/Chromium/External Extensions",
             "system_directory":"/Users/x/Library/Application Support/Chromium/NoSystemExternalExtensions","own":true,"system_files":[]}
            """)))
        XCTAssertNotNil(state.problem(userDataDir: URL(fileURLWithPath: "/Users/x/Library/Application Support/ReArc/Chromium")))
    }

    /// The self-test's data folder is under /var/folders, a link to /private/var/folders. The 159
    /// engine names its absent system folder by the real path; Foundation resolves only paths that
    /// exist, so the comparison resolves the nearest existing folder (2026-12-01, a false FAIL).
    func testAnAbsentSystemFolderNamedByItsRealPathIsInsideALinkedDataFolder() throws {
        let made = FileManager.default.temporaryDirectory.appendingPathComponent("rearc-diag-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: made) }
        XCTAssertTrue(made.path.hasPrefix("/var/") || made.path.hasPrefix("/private/var/"), made.path)
        let linked = "/var/" + made.path.components(separatedBy: "/var/").dropFirst().joined(separator: "/var/")
        let real = "/private" + linked
        for (data, system) in [(linked, real), (real, real), (linked, linked), (real, linked)] {
            let state = EngineDiagnostics.ExternalExtensionsState(
                userDataDirectory: data, userDirectory: data + "/External Extensions",
                systemDirectory: system + "/NoSystemExternalExtensions", own: true, systemFiles: [])
            XCTAssertNil(state.problem(userDataDir: URL(fileURLWithPath: data, isDirectory: true)), "\(data) \(system)")
            // Still not inside: a folder beside it whose name starts the same.
            var beside = state
            beside.systemDirectory = system + "x/NoSystemExternalExtensions"
            XCTAssertNotNil(beside.problem(userDataDir: URL(fileURLWithPath: data, isDirectory: true)), "\(data) \(system)")
        }
    }

    func testResolvedPathKeepsTheAbsentPartAndResolvesTheRest() {
        XCTAssertEqual(EngineDiagnostics.resolvedPath(URL(fileURLWithPath: "/private/var/no-such-rearc-folder/a/b")),
                       EngineDiagnostics.resolvedPath(URL(fileURLWithPath: "/var/no-such-rearc-folder/a/b")))
        XCTAssertEqual(EngineDiagnostics.resolvedPath(URL(fileURLWithPath: "/data/Chromium/../Chromium/x")), "/data/Chromium/x")
    }

    func testAnExternalExtensionsReplyThatIsNotTheStateIsRefused() {
        for text in ["", "[]", "{}", #"{"user_data_directory":"/d","user_directory":"/d/External Extensions","system_directory":"/d/x","own":true}"#,
                     #"{"user_data_directory":"/d","user_directory":"/d/External Extensions","system_directory":"/d/x","own":"yes","system_files":[]}"#,
                     #"{"user_data_directory":"/d","user_directory":"/d/External Extensions","system_directory":"","own":true,"system_files":[]}"#,
                     #"{"user_data_directory":"/d","user_directory":"/d/External Extensions","system_directory":"/d/x","own":true,"system_files":[1]}"#] {
            XCTAssertNil(EngineDiagnostics.externalExtensionsState(json: json(text)), text)
        }
    }

    // MARK: Safe Browsing on a tab

    private let whole = """
        {"compiled":true,"navigation_observer":true,"async_check_tracker":true,"password_reuse_client":true,"tab_observer":true,
         "client_side_detection_host":true,"trigger_creator":true,"suspicious_site_trigger":false,"chromium_tab":false}
        """

    func testATabWithEveryHelperIsAccepted() throws {
        let state = try XCTUnwrap(EngineDiagnostics.safeBrowsingTabState(json: json(whole)))
        XCTAssertEqual(state.count, 9)
        XCTAssertNil(EngineDiagnostics.safeBrowsingProblem(state))
        // The suspicious site trigger is not required: Chromium starts it only for some profiles.
        var with = state
        with["suspicious_site_trigger"] = true
        XCTAssertNil(EngineDiagnostics.safeBrowsingProblem(with))
    }

    /// Each helper a tab must hold, the phishing detection on the page among them, is missed
    /// when it is false and when the reply leaves it out.
    func testAMissingHelperIsAProblemAndNamed() throws {
        let state = try XCTUnwrap(EngineDiagnostics.safeBrowsingTabState(json: json(whole)))
        XCTAssertTrue(EngineDiagnostics.requiredSafeBrowsingHelpers.contains("client_side_detection_host"))
        for helper in EngineDiagnostics.requiredSafeBrowsingHelpers {
            var without = state
            without[helper] = false
            XCTAssertEqual(EngineDiagnostics.safeBrowsingProblem(without), "the tab lacks \(helper)")
            without[helper] = nil
            XCTAssertEqual(EngineDiagnostics.safeBrowsingProblem(without), "the tab lacks \(helper)")
        }
    }

    /// A tab of the shell's must not be what Chromium calls a tab: it has no browser window.
    func testATabChromiumTakesForItsOwnIsAProblem() throws {
        var state = try XCTUnwrap(EngineDiagnostics.safeBrowsingTabState(json: json(whole)))
        state["chromium_tab"] = true
        XCTAssertEqual(EngineDiagnostics.safeBrowsingProblem(state), "Chromium takes the tab for one with a browser window")
        state["chromium_tab"] = nil
        XCTAssertNotNil(EngineDiagnostics.safeBrowsingProblem(state))
    }

    func testOnlyBooleansAreAState() {
        for text in ["", "[]", "{}", #"{"compiled":1}"#, #"{"compiled":"true"}"#, #"{"compiled":true,"tab_observer":null}"#] {
            XCTAssertNil(EngineDiagnostics.safeBrowsingTabState(json: json(text)), text)
        }
        XCTAssertEqual(EngineDiagnostics.safeBrowsingTabState(json: json(#"{"compiled":false}"#)), ["compiled": false])
    }
}
