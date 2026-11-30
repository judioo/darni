import AppKit
import XCTest
@testable import ReArc
@testable import SidebarModel

/// Other apps' AppleScript commands applied to the browser (agent integration
/// step 3; security/PRE-agent-integration-applescript.md). The Apple Event
/// layer is Cocoa scripting's: these call the controller as the commands do,
/// and `ScriptingDictionaryTests` checks the dictionary itself.
@MainActor
final class ScriptingControllerTests: XCTestCase {
    private var clock = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private var lines: [String] = []
    private let terminal = ScriptSender(bundleID: "com.apple.Terminal", name: "Terminal")

    private func make(allowed: Bool = true) throws -> (BrowserViewModel, ScriptingController, home: Space, work: Space) {
        let store = SidebarStore(spaces: [Space(name: "Home", sortRank: "a")])
        let work = store.addSpace(name: "Work", profileID: store.activeProfileID)
        let home = store.spaces[0]
        store.selectSpace(home.id)
        let mine = store.addTab(kind: .today, title: "Mine", url: URL(string: "https://mine.test/")!, in: home.id)
        store.selectTab(mine.id)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("rearc-scripting-\(UUID().uuidString)")
        let model = BrowserViewModel(store: store, persistence: SidebarFilePersistence(fileURL: directory.appendingPathComponent("sidebar.json")),
                                     syncEngine: LocalSyncEngine(), faviconStore: FaviconStore(directory: nil))
        model.windowPresenter = RecordingWindowPresenter()
        model.keyWindowProvider = { nil }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "rearc-scripting-\(UUID().uuidString)"))
        defaults.set(allowed, forKey: ScriptingControlPreference.key)
        let controller = ScriptingController(model: model, defaults: defaults, logFile: nil)
        controller.clock = { [unowned self] in self.clock }
        controller.questionOpen = { false }
        controller.writeLog = { [unowned self] in self.lines.append($0) }
        return (model, controller, home, work)
    }

    private func token(_ controller: ScriptingController, _ name: String) throws -> String {
        try XCTUnwrap(controller.listSpaces(from: terminal).get().first { $0.name == name }).id
    }

    // MARK: Ruling 1: off by default, then every command fails

    func testWithTheSwitchOffNothingIsListedOrDone() throws {
        let (model, controller, home, work) = try make(allowed: false)
        let tabs = model.store.displayTabs(in: home.id).count + model.store.displayTabs(in: work.id).count
        XCTAssertEqual(try? controller.listSpaces(from: terminal).get(), nil)
        if case .failure(let refusal) = controller.listSpaces(from: terminal) { XCTAssertEqual(refusal, .switchOff) } else { XCTFail() }
        // A token from an earlier, allowed moment does not help either.
        controller.defaults.set(true, forKey: ScriptingControlPreference.key)
        let workToken = try token(controller, "Work")
        controller.defaults.set(false, forKey: ScriptingControlPreference.key)
        clock.addTimeInterval(5)
        XCTAssertEqual(controller.focusSpace(workToken, from: terminal).refusal, .switchOff)
        XCTAssertEqual(controller.openURL("https://a.test/", inSpace: workToken, from: terminal).refusal, .switchOff)
        XCTAssertEqual(model.store.activeSpaceID, home.id)
        XCTAssertEqual(model.store.displayTabs(in: home.id).count + model.store.displayTabs(in: work.id).count, tabs)
        XCTAssertTrue(lines.last?.hasSuffix("refused: switch off") == true)
    }

    func testTheSwitchDefaultsOffInAFreshInstall() throws {
        let (model, _, _, _) = try make()
        let fresh = ScriptingController(model: model, defaults: try XCTUnwrap(UserDefaults(suiteName: "rearc-fresh-\(UUID().uuidString)")), logFile: nil)
        XCTAssertFalse(fresh.isAllowed)
    }

    // MARK: Ruling 2 and 4: the listing

    func testListingGivesNamesAndTokensAndNeverPrivateWindows() throws {
        let (model, controller, _, _) = try make()
        let privateWindow = model.openPrivateWindow(url: URL(string: "https://private.test/")!)
        let rows = try controller.listSpaces(from: terminal).get()
        XCTAssertEqual(rows.map(\.name), ["Home", "Work"])
        XCTAssertTrue(rows.allSatisfy { $0.kind == .profile && $0.id.hasPrefix("space-") })
        XCTAssertFalse(rows.contains { $0.id.contains(privateWindow.id.uuidString) || $0.name.contains("private") })
        XCTAssertFalse(rows.contains { row in model.store.spaces.contains { row.id.contains($0.id.uuidString) } }, "never the sync ids")
        XCTAssertEqual(lines.last, "com.apple.Terminal list spaces space=- url=- done: 2 spaces")
    }

    // MARK: Ruling 5: focus space

    func testFocusSwitchesTheSpaceWhenThePersonIsIdle() throws {
        let (model, controller, _, work) = try make()
        let workToken = try token(controller, "Work")
        XCTAssertNoThrow(try controller.focusSpace(workToken, from: terminal).get())
        XCTAssertEqual(model.store.activeSpaceID, work.id)
        XCTAssertEqual(lines.last, "com.apple.Terminal focus space space=\(workToken) url=- done: switched")
    }

    func testFocusIsRefusedWithinTwoSecondsOfInput() throws {
        let (model, controller, home, work) = try make()
        let workToken = try token(controller, "Work")
        model.noteUserInput(at: clock.addingTimeInterval(-1.5))
        XCTAssertEqual(controller.focusSpace(workToken, from: terminal).refusal, .personActive)
        XCTAssertEqual(model.store.activeSpaceID, home.id, "the person's typing stays where it was")
        clock.addTimeInterval(1)
        XCTAssertNoThrow(try controller.focusSpace(workToken, from: terminal).get())
        XCTAssertEqual(model.store.activeSpaceID, work.id)
    }

    func testFocusIsRefusedWhileAQuestionIsOpen() throws {
        let (model, controller, home, _) = try make()
        let workToken = try token(controller, "Work")
        controller.questionOpen = { true }
        XCTAssertEqual(controller.focusSpace(workToken, from: terminal).refusal, .questionOpen)
        XCTAssertEqual(model.store.activeSpaceID, home.id)
        XCTAssertTrue(lines.last?.hasSuffix("refused: question open") == true)
    }

    func testDarnisOwnCardsCountAsQuestions() throws {
        let (model, _, _, _) = try make()
        XCTAssertFalse(model.holdsQuestionForOtherApps)
        model.isCommandBarPresented = true
        XCTAssertTrue(model.holdsQuestionForOtherApps, "the person is typing an address")
        model.isCommandBarPresented = false
        model.isAirTrafficControlPresented = true
        XCTAssertTrue(model.holdsQuestionForOtherApps)
    }

    func testFocusOnAnUnknownOrStaleIdFails() throws {
        let (model, controller, _, _) = try make()
        defer { withExtendedLifetime(model) {} }
        XCTAssertEqual(controller.focusSpace("space-0000000000000000", from: terminal).refusal, .unknownSpace)
        clock.addTimeInterval(1)
        XCTAssertEqual(controller.focusSpace(UUID().uuidString, from: terminal).refusal, .unknownSpace)
    }

    func testFocusOnceASecondPerApp() throws {
        let (model, controller, _, _) = try make()
        defer { withExtendedLifetime(model) {} }
        let homeToken = try token(controller, "Home"), workToken = try token(controller, "Work")
        XCTAssertNoThrow(try controller.focusSpace(workToken, from: terminal).get())
        XCTAssertEqual(controller.focusSpace(homeToken, from: terminal).refusal, .tooMany)
        XCTAssertNoThrow(try controller.focusSpace(homeToken, from: ScriptSender(bundleID: "com.other", name: "Other")).get())
    }

    // MARK: Ruling 5: open url

    func testOpenWhileThePersonIsActiveAddsAnUnselectedTab() throws {
        let (model, controller, home, _) = try make()
        let store = model.store
        let homeToken = try token(controller, "Home")
        let before = store.displayTabs(in: home.id).map(\.url)
        let selected = store.selectedTabID
        model.noteUserInput(at: clock)
        XCTAssertNoThrow(try controller.openURL("https://docs.test/page?token=secret", inSpace: homeToken, from: terminal).get())
        let after = store.displayTabs(in: home.id)
        XCTAssertEqual(after.count, before.count + 1, "a new tab")
        XCTAssertEqual(Array(after.map(\.url).filter { before.contains($0) }), before, "no existing tab navigated")
        XCTAssertEqual(store.selectedTabID, selected, "not selected while the person is active")
        XCTAssertEqual(model.toast?.message, "Opened by Terminal")
        XCTAssertEqual(lines.last, "com.apple.Terminal open url space=\(homeToken) url=https://docs.test done: opened in the background")
    }

    func testOpenInASpaceNotOnScreenStaysThere() throws {
        let (model, controller, home, work) = try make()
        let workToken = try token(controller, "Work")
        XCTAssertNoThrow(try controller.openURL("example.com", inSpace: workToken, from: terminal).get())
        XCTAssertEqual(model.store.activeSpaceID, home.id)
        let tab = try XCTUnwrap(model.store.displayTabs(in: work.id).first { $0.url.absoluteString == "https://example.com" })
        XCTAssertNotEqual(model.store.selectedTabID, tab.id)
    }

    func testOpenWhenIdleInTheSpaceOnScreenSelectsTheNewTab() throws {
        let (model, controller, home, _) = try make()
        let homeToken = try token(controller, "Home")
        XCTAssertNoThrow(try controller.openURL("http://localhost:3000/", inSpace: homeToken, from: terminal).get())
        let tab = try XCTUnwrap(model.store.displayTabs(in: home.id).first { $0.url.absoluteString == "http://localhost:3000/" })
        XCTAssertEqual(model.store.selectedTabID, tab.id)
    }

    func testOpenRefusesOtherSchemesUserInfoAndUnknownSpaces() throws {
        let (model, controller, home, _) = try make()
        let homeToken = try token(controller, "Home")
        let count = model.store.displayTabs(in: home.id).count
        XCTAssertEqual(controller.openURL("file:///etc/hosts", inSpace: homeToken, from: terminal).refusal, .notWebAddress)
        XCTAssertEqual(controller.openURL("javascript:alert(1)", inSpace: homeToken, from: terminal).refusal, .notWebAddress)
        XCTAssertEqual(controller.openURL("https://u:p@a.test/", inSpace: homeToken, from: terminal).refusal, .userInfo)
        XCTAssertEqual(controller.openURL("https://a.test/", inSpace: "nope", from: terminal).refusal, .unknownSpace)
        XCTAssertEqual(model.store.displayTabs(in: home.id).count, count)
        XCTAssertTrue(lines.contains { $0.hasSuffix("url=- refused: not http(s)") }, "a refused address is not logged")
    }

    func testOpenTenInTenSecondsThenOneToastAndNothingQueued() throws {
        let (model, controller, home, _) = try make()
        let homeToken = try token(controller, "Home")
        let count = model.store.displayTabs(in: home.id).count
        for index in 0..<15 { _ = controller.openURL("https://a.test/\(index)", inSpace: homeToken, from: terminal) }
        XCTAssertEqual(model.store.displayTabs(in: home.id).count, count + 10)
        XCTAssertEqual(model.toast?.message, "Terminal tried to open many tabs; Darni stopped it")
        let toast = model.toast?.id
        _ = controller.openURL("https://a.test/again", inSpace: homeToken, from: terminal)
        XCTAssertEqual(model.toast?.id, toast, "one toast for the burst")
        clock.addTimeInterval(10)
        XCTAssertEqual(model.store.displayTabs(in: home.id).count, count + 10, "nothing refused opens later")
        XCTAssertNoThrow(try controller.openURL("https://a.test/later", inSpace: homeToken, from: terminal).get())
    }

    func testAContainerSpaceIsListedAsAContainer() throws {
        let (model, controller, _, work) = try make()
        let container = try XCTUnwrap(model.store.createContainer(forSpace: work.id))
        let row = try XCTUnwrap(controller.listSpaces(from: terminal).get().first { $0.name == "Work" })
        XCTAssertEqual(row.kind, .container)
        XCTAssertEqual(row.profile, container.name)
    }

    func testTheToastNameIsOneShortLine() {
        XCTAssertEqual(ScriptingController.toastName(ScriptSender(bundleID: "x", name: "  Visual\nStudio   Code ")), "Visual Studio Code")
        XCTAssertEqual(ScriptingController.toastName(ScriptSender(bundleID: "x", name: String(repeating: "a", count: 40))).count, 32)
        XCTAssertEqual(ScriptingController.toastName(ScriptSender(bundleID: "x", name: " ")), "An app")
    }

    func testTheSenderIsTheAppAboveAProcessWithoutABundle() {
        // This test process has no bundle ID of its own; whatever app ran it, the walk ends at one or at "unknown".
        let sender = ScriptSender.responsible(for: getpid())
        XCTAssertFalse(sender.bundleID.isEmpty)
        XCTAssertEqual(ScriptSender.responsible(for: 999_999), .unknown, "no such process")
    }

    func testTheLogFileRotates() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("rearc-scripting-log-\(UUID().uuidString)")
        let file = directory.appendingPathComponent("scripting.log")
        let line = String(repeating: "x", count: 1000)
        for _ in 0..<300 { ScriptingLog.append(line, to: file) }
        let size = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int)
        XCTAssertLessThanOrEqual(size, ScriptingLog.maxBytes)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.appendingPathExtension("1").path), "one older file is kept")
        try? FileManager.default.removeItem(at: directory)
    }
}

/// Darni.sdef: no hidden surface (ruling 7).
final class ScriptingDictionaryTests: XCTestCase {
    private var sdef: XMLDocument {
        get throws {
            let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Resources/Darni.sdef")
            return try XMLDocument(contentsOf: url, options: [])
        }
    }

    func testOnlyTheThreeCommandsAndNoStandardSuite() throws {
        let document = try sdef
        let suites = try document.nodes(forXPath: "//suite/@name").compactMap(\.stringValue)
        XCTAssertEqual(suites, ["Darni Suite"])
        let commands = try document.nodes(forXPath: "//command/@name").compactMap(\.stringValue)
        XCTAssertEqual(commands, ["list spaces", "focus space", "open url"])
        for verb in ["make", "delete", "set", "close", "save", "print", "duplicate", "count", "exists", "move", "quit", "open", "get"] {
            XCTAssertFalse(commands.contains(verb), verb)
        }
        XCTAssertTrue(try document.nodes(forXPath: "//element | //contents | //enumeration | //value-type | //*[local-name()='include']").isEmpty,
                      "no element classes and nothing pulled in")
        XCTAssertTrue(try document.nodes(forXPath: "//synonym | //responds-to").isEmpty)
    }

    func testTheApplicationHasOnlyNameAndVersion() throws {
        let document = try sdef
        let classes = try document.nodes(forXPath: "//class/@name").compactMap(\.stringValue)
        XCTAssertEqual(classes, ["application"], "no window, tab or document class")
        let properties = try document.nodes(forXPath: "//class[@name='application']/property/@name").compactMap(\.stringValue)
        XCTAssertEqual(properties, ["name", "version"])
        let access = try document.nodes(forXPath: "//class/property/@access").compactMap(\.stringValue)
        XCTAssertEqual(access, ["r", "r"], "read only")
        let keys = try document.nodes(forXPath: "//class/property/cocoa/@key").compactMap(\.stringValue)
        XCTAssertEqual(keys, ["darniScriptName", "darniScriptVersion"])
        XCTAssertEqual(NSApplication.shared.value(forKey: "darniScriptName") as? String, "Darni")
    }

    func testEachCommandIsItsOwnScriptCommandClass() throws {
        let classes = try sdef.nodes(forXPath: "//command/cocoa/@class").compactMap(\.stringValue)
        XCTAssertEqual(classes, ["DarniListSpacesCommand", "DarniFocusSpaceCommand", "DarniOpenURLCommand"])
        for name in classes {
            let type: AnyClass? = NSClassFromString(name)
            XCTAssertNotNil(type, name)
            XCTAssertTrue(type?.isSubclass(of: NSScriptCommand.self) == true, name)
        }
    }

    @MainActor
    func testABuildWithoutTheDictionaryOffersNoSwitch() {
        // The test runner's bundle has no OSAScriptingDefinition: Settings hides the switch there.
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("rearc-sdef-\(UUID().uuidString)/sidebar.json")
        let model = BrowserViewModel(store: SidebarStore(spaces: [Space(name: "A")]), persistence: SidebarFilePersistence(fileURL: file))
        XCTAssertFalse(model.engineHost.supportsOtherAppsControl)
    }
}

private extension Result where Success == Void, Failure == ScriptRefusal {
    var refusal: ScriptRefusal? {
        if case .failure(let refusal) = self { return refusal }
        return nil
    }
}
