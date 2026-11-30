import XCTest
@testable import ReArc

/// Engine tab/110 (`extension_current_window_incognito`, first in Chromium
/// 159): an extension allowed in Incognito is given a focused private window
/// as its current window. Security asked for a self-test step for the 159
/// release candidate; it must not run on 156, which has no tab/110 and ships
/// until the pin moves.
final class ExtensionCurrentWindowTests: XCTestCase {
    private let feature = "extension_current_window_incognito"

    /// The 156 engine that ships: every feature but tab/110's.
    private var engine156: ChromiumCapabilities {
        ChromiumCapabilities(abiMinorVersion: 74, hasFeature: { $0 != self.feature })
    }

    /// The 159 engine.
    private var engine159: ChromiumCapabilities {
        ChromiumCapabilities(abiMinorVersion: 77, hasFeature: { _ in true })
    }

    // MARK: The gate

    func testTheStepRunsOnlyOnAnEngineThatReportsTheFeature() {
        XCTAssertNil(engine159.currentWindowSelfTestSkip, "an engine with tab/110 runs the step")
        let skip = engine156.currentWindowSelfTestSkip
        XCTAssertEqual(skip?.hasPrefix("SKIP (engine without tab/110)"), true, "156 logs the skip and passes: \(skip ?? "nil")")
        XCTAssertEqual(skip?.contains(feature), true, "the line names the feature that is missing")
        XCTAssertNotNil(ChromiumCapabilities.none.currentWindowSelfTestSkip, "an engine that reports nothing skips it too")
    }

    func testOnlyTheFeaturesNameSaysAnEngineHasIt() {
        XCTAssertTrue(engine159.extensionCurrentWindowIncognito)
        XCTAssertFalse(engine156.extensionCurrentWindowIncognito, "tab/110 made no new ABI minor: a high minor alone is not it")
        XCTAssertFalse(ChromiumCapabilities(abiMinorVersion: 99, hasFeature: { $0 != self.feature }).extensionCurrentWindowIncognito)
        XCTAssertTrue(ChromiumCapabilities(abiMinorVersion: 74, hasFeature: { _ in true }).extensionCurrentWindowIncognito,
                      "a 156-numbered engine that carried the patch would say so by name")
        XCTAssertFalse(ChromiumCapabilities.none.extensionCurrentWindowIncognito)
    }

    func testItNeedsExtensionWindowsAndPrivateProfiles() {
        XCTAssertFalse(ChromiumCapabilities(abiMinorVersion: 77, hasFeature: { $0 != "extension_windows" }).extensionCurrentWindowIncognito,
                       "the current window is one of the windows the shell reports")
        XCTAssertFalse(ChromiumCapabilities(abiMinorVersion: 77, hasFeature: { $0 != "profile_off_the_record" }).extensionCurrentWindowIncognito,
                       "with no private window there is nothing to be given")
        XCTAssertFalse(ChromiumCapabilities(abiMinorVersion: 35, hasFeature: { _ in true }).extensionCurrentWindowIncognito)
    }

    func testTheSummaryListsTheFlag() {
        XCTAssertTrue(engine159.summary.contains("\(feature)=1"))
        XCTAssertTrue(engine156.summary.contains("\(feature)=0"))
    }

    // MARK: What the popup fixture says

    private func report(popup: String, worker: String, incognitoTabs: Int) -> ExtensionCurrentWindowReport? {
        ExtensionCurrentWindowReport(popupTitle: "popup:1 {\"popup\":\(popup),\"worker\":\(worker),\"incognitoTabs\":\(incognitoTabs)}")
    }

    private let privateView = #"{"tabs":[{"id":41,"windowId":2,"incognito":true}],"window":{"id":2,"incognito":true,"focused":true}}"#
    private let browserView = #"{"tabs":[{"id":7,"windowId":1,"incognito":false}],"window":{"id":1,"incognito":false,"focused":false}}"#

    func testATitleWithoutAReportIsNoReport() {
        XCTAssertNil(ExtensionCurrentWindowReport(popupTitle: "popup:1"), "in a browser window that has the keyboard the title stays as it was")
        XCTAssertNil(ExtensionCurrentWindowReport(popupTitle: nil))
        XCTAssertNil(ExtensionCurrentWindowReport(popupTitle: "popup"))
        XCTAssertNil(ExtensionCurrentWindowReport(popupTitle: "popup:1 not json"))
        XCTAssertNil(ExtensionCurrentWindowReport(popupTitle: "popup:2 {\"popup\":{},\"worker\":{},\"incognitoTabs\":0}"))
    }

    func testAnAllowedExtensionGivenThePrivateWindowPasses() throws {
        let seen = try XCTUnwrap(report(popup: privateView, worker: privateView, incognitoTabs: 1))
        XCTAssertTrue(seen.popup.isExactly(tab: 41, window: 2), "the popup's current window is the private one, its active tab the private tab")
        XCTAssertTrue(seen.worker.isExactly(tab: 41, window: 2))
        XCTAssertFalse(seen.popup.isExactly(tab: 42, window: 2), "another tab of the window is not it")
        XCTAssertFalse(seen.popup.namesNothingPrivate(tab: 41, window: 2))
    }

    func testWhatTheEngineGaveBeforeTheFixFails() throws {
        // 156: clicked in the private tab, the allowed extension was given the browser window and its tab.
        let before = try XCTUnwrap(report(popup: browserView, worker: browserView, incognitoTabs: 1))
        XCTAssertFalse(before.popup.isExactly(tab: 41, window: 2), "the step fails on an engine that gives the browser window")
        XCTAssertFalse(before.worker.isExactly(tab: 41, window: 2))
        // The private tab named, but in a window that is not said to be incognito: not it either.
        let half = #"{"tabs":[{"id":41,"windowId":2,"incognito":true}],"window":{"id":1,"incognito":false,"focused":false}}"#
        XCTAssertFalse(try XCTUnwrap(report(popup: half, worker: privateView, incognitoTabs: 1)).popup.isExactly(tab: 41, window: 2))
    }

    func testAnExtensionThatIsNotAllowedMustBeGivenNothingPrivate() throws {
        let blind = try XCTUnwrap(report(popup: browserView, worker: browserView, incognitoTabs: 0))
        XCTAssertTrue(blind.popup.namesNothingPrivate(tab: 41, window: 2))
        XCTAssertTrue(blind.worker.namesNothingPrivate(tab: 41, window: 2))
        XCTAssertEqual(blind.incognitoTabs, 0)
        // No current window at all is nothing private either.
        let none = #"{"tabs":[],"window":{"error":"No matching shell window."}}"#
        XCTAssertTrue(try XCTUnwrap(report(popup: none, worker: none, incognitoTabs: 0)).popup.namesNothingPrivate(tab: 41, window: 2))

        // Any of these would be a leak.
        let leaks = [
            privateView,
            #"{"tabs":[{"id":41,"windowId":1,"incognito":false}],"window":{"id":1,"incognito":false,"focused":false}}"#,
            #"{"tabs":[{"id":7,"windowId":2,"incognito":false}],"window":{"id":1,"incognito":false,"focused":false}}"#,
            #"{"tabs":[{"id":7,"windowId":1,"incognito":true}],"window":{"id":1,"incognito":false,"focused":false}}"#,
            #"{"tabs":[],"window":{"id":2,"incognito":false,"focused":true}}"#,
            #"{"tabs":[],"window":{"id":9,"incognito":true,"focused":true}}"#,
        ]
        for leak in leaks {
            let leaked = try XCTUnwrap(report(popup: leak, worker: browserView, incognitoTabs: 0), leak)
            XCTAssertFalse(leaked.popup.namesNothingPrivate(tab: 41, window: 2), "\(leak) names the private tab, its window or an incognito one")
        }
    }

    func testAServiceWorkerThatDidNotAnswerIsRead() throws {
        let silent = try XCTUnwrap(report(popup: browserView, worker: #"{"error":"Could not establish connection."}"#, incognitoTabs: 0))
        XCTAssertEqual(silent.worker.error, "Could not establish connection.")
        XCTAssertFalse(silent.worker.isExactly(tab: 41, window: 2))
    }
}
