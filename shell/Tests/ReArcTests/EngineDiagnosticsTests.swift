import XCTest
@testable import ReArc

/// The engine's diagnostic replies (ABI 1.75 and 1.76, the Chromium 159 move): parsed and judged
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
