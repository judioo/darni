import AppKit
import SwiftUI
import XCTest
@testable import ReArc
@testable import SidebarModel

/// The sheets that drew the system's push buttons (consistency review of
/// 9f451c7ac..5afe671df, should 3) draw Darni's: each has the shared row
/// (`DarniSheetButtons`) and the shared inks (`darniSheetChrome`), and Return
/// and Escape still do what they did. Nothing is on screen
/// (`DarniSheetTesting`).
@MainActor
final class DarniSheetsTests: XCTestCase {
    private typealias T = DarniSheetTesting
    private var scratch: URL!

    override func setUp() {
        super.setUp()
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("darni-sheets-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: scratch)
        super.tearDown()
    }

    private func makeModel(spaces: [Space] = [Space(name: "Main", sortRank: "a")]) -> BrowserViewModel {
        let model = BrowserViewModel(
            store: SidebarStore(spaces: spaces),
            persistence: SidebarFilePersistence(fileURL: scratch.appendingPathComponent("sidebar-\(UUID().uuidString).json")),
            syncEngine: LocalSyncEngine(),
            faviconStore: FaviconStore(directory: nil)
        )
        model.tabUnloadDefaults = UserDefaults(suiteName: "darni-sheets-\(UUID().uuidString)")!
        model.externalLinkDefaults = UserDefaults(suiteName: "darni-sheets-links-\(UUID().uuidString)")!
        model.linkPasteboard = NSPasteboard(name: NSPasteboard.Name("darni-sheets-\(UUID().uuidString)"))
        return model
    }

    private func mount<V: View>(_ view: V, width: CGFloat = 560, height: CGFloat = 620, dark: Bool = false) -> NSView {
        DarniMenuTesting.mount(view, size: NSSize(width: width, height: height), dark: dark, test: self)
    }

    // MARK: 1. Extension reinstall

    func testTheExtensionSheetHasDarnisDoneAndReturnIsDone() throws {
        T.assertIsADarniSheet(try T.code("ReArc/Import/ExtensionReinstallView.swift", from: "struct ExtensionReinstallView"), "extension reinstall", buttons: 1)
        XCTAssertTrue(try DarniMenuTesting.code("ReArc/Import/ExtensionReinstallView.swift")
            .contains("Button(\"Open in Web Store\") { session.openStore(item) }\n                                .buttonStyle(.darniSheet)"))

        let model = makeModel()
        let pending = PendingExtensionReinstall(queue: ExtensionReinstallQueue([], into: model.store.activeProfileID), from: "Arc")
        let session = ExtensionReinstallSession(model: model, pending: pending)
        for dark in [false, true] {
            let host = mount(ExtensionReinstallView(session: session), dark: dark)
            XCTAssertTrue(try T.isEnabled("Done", in: host))

            model.isExtensionReinstallPresented = true
            XCTAssertTrue(try T.type(T.returnKey, in: host), "Return is Done's")
            XCTAssertFalse(model.isExtensionReinstallPresented)

            model.isExtensionReinstallPresented = true
            try T.press("Done", in: host)
            XCTAssertFalse(model.isExtensionReinstallPresented)

            model.isExtensionReinstallPresented = true
            try T.type(T.escape, in: host)
            XCTAssertTrue(model.isExtensionReinstallPresented, "the sheet never had a Cancel: Escape leaves it")
        }
    }

    // MARK: 2. Legacy Boost editor

    func testTheBoostEditorHasDarnisButtonsAndReturnSavesButNotFromTheCode() throws {
        T.assertIsADarniSheet(try T.code("ReArc/Boosts/LegacyBoostEditorView.swift", from: "struct LegacyBoostEditorView", to: "enum BoostFilePanels"),
                              "legacy boost editor", buttons: 1)

        let model = makeModel()
        let tab = model.store.addTab(kind: .today, title: "Site", url: URL(string: "https://legacy.test/")!)
        model.store.selectTab(tab.id)
        XCTAssertNil(model.executeCommand(.newLegacyBoost, commandID: nil))
        let id = try XCTUnwrap(model.legacyBoostEditorID)
        func savedCSS() -> String? { model.store.boostLibrary().package(id: id)?.scriptBoost?.css }
        let before = savedCSS()

        let host = mount(LegacyBoostEditorView(model: model, packageID: id))
        for label in ["Export…", "Cancel", "Save"] { XCTAssertTrue(try T.isEnabled(label, in: host), label) }

        // Typing CSS: Return is a new line of it, and nothing is saved.
        let css = try XCTUnwrap(T.editors(in: host).first, "the CSS editor")
        let text = try T.focus(css, in: host)
        T.typeText("h1 { color: red }", into: text, in: host)
        XCTAssertFalse(try T.type(T.returnKey, in: host), "Save does not take Return from the code")
        XCTAssertEqual(css.string, "h1 { color: red }\n")
        XCTAssertEqual(savedCSS(), before, "nothing is saved by a new line")

        // With the code left, Return saves.
        T.unfocus(host)
        XCTAssertTrue(try T.type(T.returnKey, in: host), "Return is Save's")
        XCTAssertEqual(savedCSS(), "h1 { color: red }\n")

        XCTAssertTrue(try T.type(T.escape, in: host), "Escape is Cancel's")
        XCTAssertEqual(savedCSS(), "h1 { color: red }\n", "Cancel saves nothing more")
    }

    // MARK: 3. Space editor

    func testTheSpaceEditorHasDarnisButtonsAndReturnIsDone() throws {
        T.assertIsADarniSheet(try DarniMenuTesting.code("ReArc/Sidebar/SpaceEditorView.swift"), "space editor", buttons: 0)

        let model = makeModel(spaces: [Space(name: "Main", sortRank: "a"), Space(name: "Side", sortRank: "b")])
        let space = try XCTUnwrap(model.store.spaces.first)
        let host = mount(SpaceEditorView(model: model, spaceID: space.id), width: 400)
        XCTAssertTrue(try T.isEnabled("Done", in: host))
        XCTAssertTrue(try T.isEnabled("Delete Space…", in: host))

        // Return in the name is Done: the name is kept.
        let field = try XCTUnwrap(T.fields(in: host).first, "the name")
        let text = try T.focus(field, in: host)
        text.selectAll(nil)
        T.typeText("Work", into: text, in: host)
        XCTAssertFalse(try T.type(T.returnKey, in: host), "the field has Return while it is typed in")
        XCTAssertEqual(model.store.space(withID: space.id)?.name, "Work")

        // Return with nothing typed is Done's too, and never Delete Space…'s.
        let again = try T.focus(field, in: host)
        again.selectAll(nil)
        T.typeText("Play", into: again, in: host)
        T.unfocus(host)
        XCTAssertTrue(try T.type(T.returnKey, in: host), "Return is Done's")
        XCTAssertEqual(model.store.space(withID: space.id)?.name, "Play")
        XCTAssertNil(model.pendingDeletion, "no key reaches Delete Space…")

        try T.press("Delete Space…", in: host)
        XCTAssertEqual(model.pendingDeletion, .space(space.id), "it asks first, as before")
    }

    func testDeleteSpaceIsOffForTheLastSpace() throws {
        let model = makeModel()
        let space = try XCTUnwrap(model.store.spaces.first)
        let host = mount(SpaceEditorView(model: model, spaceID: space.id), width: 400)
        XCTAssertFalse(try T.isEnabled("Delete Space…", in: host))
        XCTAssertTrue(try T.isEnabled("Done", in: host))
    }

    /// The profile is Darni's pop-up, with what the stock menu listed: every profile, the
    /// space's own checked and off, then New Profile… and New Container for This Space.
    func testTheSpaceEditorsProfileIsADarniPopUp() throws {
        let model = makeModel()
        let space = try XCTUnwrap(model.store.spaces.first)
        let work = try XCTUnwrap(model.store.createProfile(from: ProfileDraft(name: "Work"), createInitialSpace: false))
        let own = model.store.owningProfileID(of: space.profileID)
        let ownName = try XCTUnwrap(model.store.profile(withID: own)?.name)

        let choices = SpaceEditorView.profileOptions(for: space, store: model.store)
        XCTAssertEqual(choices.current, own)
        XCTAssertEqual(Set(choices.options.map(\.title)), [ownName, "Work"])
        XCTAssertEqual(DarniMenuTesting.titles(SpaceEditorView.profileActions(for: space, model: model)),
                       [SpaceEditorView.newProfileTitle, SpaceEditorView.newContainerTitle])

        let host = mount(SpaceEditorView(model: model, spaceID: space.id), width: 400)
        let popUp = try T.button(SpaceEditorView.profileLabel, in: host)
        XCTAssertEqual(DarniMenuTesting.value(of: popUp), ownName, "VoiceOver reads the profile in effect")
        XCTAssertNil(DarniMenuPresenter.shared.state)
        try T.press(SpaceEditorView.profileLabel, in: host)
        let menu = try XCTUnwrap(DarniMenuPresenter.shared.state, "a press opens Darni's menu")
        XCTAssertEqual(menu.label, SpaceEditorView.profileLabel)
        XCTAssertEqual(DarniMenuTesting.titles(menu.items).suffix(3), ["—", SpaceEditorView.newProfileTitle, SpaceEditorView.newContainerTitle])
        let current = try DarniMenuTesting.item(ownName, in: menu.items)
        XCTAssertTrue(current.isChecked)
        XCTAssertFalse(current.isEnabled, "the space's own profile is checked and cannot be chosen again")
        let other = try DarniMenuTesting.item("Work", in: menu.items)
        XCTAssertTrue(other.isEnabled)
        XCTAssertFalse(other.isChecked)

        // Another profile asks first: nothing moves at the pick.
        menu.pick(try XCTUnwrap(menu.items.firstIndex { $0.title == "Work" }))
        DarniMenuTesting.settle(host)
        XCTAssertEqual(model.store.space(withID: space.id)?.profileID, space.profileID, "a profile change asks before it moves the space")
        let question = model.spaceProfileChangeMessage(SpaceProfileChange(spaceID: space.id, profileID: work.id))
        XCTAssertTrue(try T.isEnabled(question.action, in: host), "the question is asked in the sheet, with its own button")

        // New Container for This Space does it at once, as the stock menu's row did.
        try DarniMenuTesting.item(SpaceEditorView.newContainerTitle, in: SpaceEditorView.profileActions(for: space, model: model)).action()
        XCTAssertNotNil(model.store.container(ofSpace: space.id))
        XCTAssertEqual(DarniMenuTesting.titles(SpaceEditorView.profileActions(for: try XCTUnwrap(model.store.space(withID: space.id)), model: model)),
                       [SpaceEditorView.newProfileTitle], "a container's space is offered no second container")
    }

    // MARK: 4. Content blocking, Advanced

    func testTheBlockingSheetHasDarnisButtonsAndReturnIsDoneButNotFromItsText() throws {
        T.assertIsADarniSheet(try T.code("ReArc/Settings/ContentBlockingSettingsViews.swift", from: "struct ContentBlockingAdvancedView"),
                              "content blocking, Advanced", buttons: 2)
        let code = try T.code("ReArc/Settings/ContentBlockingSettingsViews.swift", from: "struct ContentBlockingAdvancedView")
        XCTAssertTrue(code.contains("Button(\"Add\", action: addException)\n                    .buttonStyle(.darniSheet)"), "Add is Darni's sheet button")
        XCTAssertEqual(T.count(#"\.buttonStyle\(\.borderless\)"#, in: code), 1, "the other is a site's trash glyph")

        let model = makeModel()
        let profile = model.store.activeProfileID
        func settings() -> ContentBlockingSettings { model.store.contentBlocking(for: profile) }
        let host = mount(ContentBlockingAdvancedView(model: model, profileID: profile), height: 700)
        XCTAssertTrue(try T.isEnabled("Done", in: host))

        // A rule being typed: Return is its next line, and Done has not been pressed.
        let rules = try XCTUnwrap(T.editors(in: host).first, "Your own rules")
        let text = try T.focus(rules, in: host)
        T.typeText("||ads.example^", into: text, in: host)
        XCTAssertFalse(try T.type(T.returnKey, in: host), "Done does not take Return from the rules")
        XCTAssertEqual(rules.string, "||ads.example^\n")
        XCTAssertEqual(settings().ownRules, "", "rules take effect at Done")

        // A site being typed: Return adds it, and is not Done.
        let site = try XCTUnwrap(T.fields(in: host).first, "the site to turn blocking off for")
        let typed = try T.focus(site, in: host)
        T.typeText("example.org", into: typed, in: host)
        XCTAssertFalse(try T.type(T.returnKey, in: host), "Done does not take Return from the site")
        XCTAssertEqual(settings().exceptions, ["example.org"])
        XCTAssertEqual(settings().ownRules, "", "adding a site is not Done")

        // With no text being typed, Return is Done: the rules are kept.
        T.unfocus(host)
        XCTAssertTrue(try T.type(T.returnKey, in: host), "Return is Done's")
        XCTAssertEqual(settings().ownRules, "||ads.example^\n")
    }

    // MARK: 5. Passkeys on This Mac

    func testThePasskeysSheetHasDarnisButtonsAndReturnNeverDeletes() throws {
        T.assertIsADarniSheet(try T.code("ReArc/Settings/LocalPasskeysViews.swift", from: "struct LocalPasskeysSheet"), "local passkeys", rows: 2, buttons: 1)
        let code = try T.code("ReArc/Settings/LocalPasskeysViews.swift", from: "struct LocalPasskeysSheet")
        XCTAssertTrue(code.contains("Button(\"Delete…\") { passkeys.ask(passkey) }\n                .buttonStyle(SettingsButtonStyle())"),
                      "a row's Delete… is Settings' own button")
        XCTAssertTrue(code.contains("cancelIsDefault: true"), "the confirmation's default is Cancel")

        let ada = LocalPasskey(id: "00ff", site: "example.com", userName: "ada@example.com", displayName: "Ada Lovelace")
        let store = FixtureLocalPasskeyStore(passkeys: [ada])
        let passkeys = LocalPasskeysModel(store: store)
        passkeys.refresh()
        XCTAssertEqual(passkeys.phase, .loaded)
        let host = mount(LocalPasskeysSheet(passkeys: passkeys, profileName: "Main"), height: 520)
        XCTAssertTrue(try T.isEnabled("Done", in: host))
        XCTAssertTrue(try T.type(T.returnKey, in: host), "Return is Done's")
        XCTAssertEqual(passkeys.passkeys, [ada])

        // The confirmation: Return and Escape both cancel; only a press on Delete Passkey deletes.
        passkeys.ask(ada)
        DarniMenuTesting.settle(host)
        XCTAssertTrue(try T.isEnabled(LocalPasskeyText.deleteButton, in: host))
        XCTAssertTrue(try T.type(T.returnKey, in: host), "Return is Cancel's here")
        XCTAssertNil(passkeys.asking)
        XCTAssertEqual(passkeys.passkeys, [ada])
        XCTAssertFalse(store.calls.contains("delete \(ada.id)"))

        passkeys.ask(ada)
        DarniMenuTesting.settle(host)
        try T.type(T.escape, in: host)
        XCTAssertNil(passkeys.asking, "Escape closes the confirmation")
        XCTAssertFalse(store.calls.contains("delete \(ada.id)"))

        passkeys.ask(ada)
        DarniMenuTesting.settle(host)
        try T.press(LocalPasskeyText.cancelButton, in: host)
        XCTAssertNil(passkeys.asking)

        passkeys.ask(ada)
        DarniMenuTesting.settle(host)
        try T.press(LocalPasskeyText.deleteButton, in: host)
        XCTAssertTrue(store.calls.contains("delete \(ada.id)"), "a press on Delete Passkey deletes")
    }

    // MARK: 6. Add an Assistant

    func testTheAssistantSheetHasDarnisButtonsAndReturnAdds() throws {
        T.assertIsADarniSheet(try T.code("ReArc/Settings/MaxSettingsPane.swift", from: "struct AddAssistantSheet", to: "enum MaxPalette"),
                              "add an assistant", buttons: 0)

        var added: [[String]] = []
        let host = mount(AddAssistantSheet(add: { name, keyword, template in
            added.append([name, keyword, template])
            return "Not yet"
        }), width: 460, height: 360)
        XCTAssertTrue(try T.isEnabled("Cancel", in: host))
        XCTAssertTrue(try T.isEnabled("Add", in: host))

        XCTAssertTrue(try T.type(T.returnKey, in: host), "Return is Add's")
        XCTAssertEqual(added.count, 1)

        // Return in a field adds too, once.
        let name = try XCTUnwrap(T.fields(in: host).first, "the name")
        let text = try T.focus(name, in: host)
        T.typeText("Mine", into: text, in: host)
        XCTAssertFalse(try T.type(T.returnKey, in: host), "the field has Return while it is typed in")
        XCTAssertEqual(added.count, 2)
        XCTAssertEqual(added.last?.first, "Mine")

        try T.press("Add", in: host)
        XCTAssertEqual(added.count, 3)
        T.unfocus(host)
        XCTAssertTrue(try T.type(T.escape, in: host), "Escape is Cancel's")
        XCTAssertEqual(added.count, 3, "Cancel adds nothing")
    }

    // MARK: 7. Profile editor

    func testTheProfileEditorHasDarnisButtonsAndReturnSaves() throws {
        let code = try T.code("ReArc/Sidebar/ProfileEditorView.swift", from: "struct ProfileEditorView", to: "struct IconChooser")
        T.assertIsADarniSheet(code, "profile editor", buttons: 3)
        XCTAssertTrue(code.contains("            .buttonStyle(.darniSheet)\n            .disabled(isReadingImage)"),
                      "Choose Image…, Paste Image and Remove Image are Darni's sheet buttons")
        XCTAssertTrue(code.contains(".darniMenu(\"Avatar\") { avatarMenuItems }"), "the avatar's right-click menu is Darni's")

        var saved: [ProfileDraft] = []
        let host = mount(ProfileEditorView(draft: ProfileDraft(name: "Work"), isCreating: true, images: ProfileAvatarImageStore(directory: scratch)) { draft in
            saved.append(draft)
            return true
        }, width: 400, height: 640)
        XCTAssertTrue(try T.isEnabled("Cancel", in: host))
        XCTAssertTrue(try T.isEnabled("Create Profile", in: host))
        for label in ["Choose Image…", "Paste Image"] { XCTAssertTrue(try T.isEnabled(label, in: host), label) }

        XCTAssertTrue(try T.type(T.returnKey, in: host), "Return is Create Profile's")
        XCTAssertEqual(saved.map(\.name), ["Work"])

        // Return in the name saves too, once.
        let name = try XCTUnwrap(T.fields(in: host).first, "the name")
        let text = try T.focus(name, in: host)
        text.selectAll(nil)
        T.typeText("Play", into: text, in: host)
        XCTAssertFalse(try T.type(T.returnKey, in: host), "the field has Return while it is typed in")
        XCTAssertEqual(saved.map(\.name), ["Work", "Play"])

        T.unfocus(host)
        XCTAssertTrue(try T.type(T.escape, in: host), "Escape is Cancel's")
        XCTAssertEqual(saved.count, 2, "Cancel saves nothing")

        // The avatar's menu is a Darni menu of what the buttons under it offer.
        XCTAssertGreaterThanOrEqual(DarniMenuTesting.menuHosts(in: host).count, 1)
        let avatar = try XCTUnwrap(AccessibilityTree.element(labelled: "Avatar", in: host, maxDepth: 30), "the avatar is an element of its own")
        XCTAssertTrue((avatar.accessibilityPerformShowMenu?() as Bool?) ?? false, "the avatar takes Show Menu")
        DarniMenuTesting.settle(host)
        let menu = try XCTUnwrap(DarniMenuPresenter.shared.state)
        XCTAssertEqual(DarniMenuTesting.titles(menu.items), ["Choose Image…", "Paste Image"])
    }

    func testAProfileWithNoNameIsNotSavedByReturn() throws {
        var saved = 0
        let host = mount(ProfileEditorView(draft: ProfileDraft(name: ""), isCreating: false, images: ProfileAvatarImageStore(directory: scratch)) { _ in
            saved += 1
            return true
        }, width: 400, height: 640)
        XCTAssertFalse(try T.isEnabled("Save", in: host), "an edited profile's button reads Save")
        try T.type(T.returnKey, in: host)
        let name = try XCTUnwrap(T.fields(in: host).first)
        _ = try T.focus(name, in: host)
        try T.type(T.returnKey, in: host)
        XCTAssertEqual(saved, 0)
    }

    // MARK: The New Boost popover

    func testTheNewBoostPopoverHasDarnisButtons() throws {
        let code = try T.code("ReArc/Boosts/BoostLibraryView.swift", from: "private var newBoostForm: some View", to: "private func create()")
        T.assertIsADarniSheet(code, "new boost", buttons: 0)
        XCTAssertTrue(code.contains(".onSubmit(create)"), "Return in either field creates")
    }

    // MARK: The prompts

    /// The page's sheets, the passkey sheet and Darni's own question draw their pair with the
    /// same row. The question's keys are its key view's, so its row carries none.
    func testThePromptsDrawTheirPairWithTheSharedRow() throws {
        let pages = try DarniMenuTesting.code("ReArc/Prompts/PagePromptViews.swift")
        XCTAssertEqual(T.count(#"DarniSheetButtons\("#, in: pages), 3, "a page's dialog, its sign-in and its certificate")
        XCTAssertEqual(T.count(#"\.keyboardShortcut\("#, in: pages), 0)
        XCTAssertEqual(T.count(#"PromptButtonStyle\((prominent: true, )?large: true\)"#, in: pages), 0, "no sheet pair is written by hand")

        let passkey = try DarniMenuTesting.code("ReArc/Prompts/PasskeySheetView.swift")
        XCTAssertEqual(T.count(#"DarniSheetButtons\("#, in: passkey), 1)
        XCTAssertEqual(T.count(#"\.keyboardShortcut\("#, in: passkey), 0)
        XCTAssertEqual(T.count(#"PromptButtonStyle\("#, in: passkey), 0)

        let confirm = try DarniMenuTesting.code("ReArc/Prompts/DarniConfirm.swift")
        XCTAssertEqual(T.count(#"DarniSheetButtons\("#, in: confirm), 1)
        XCTAssertTrue(confirm.contains("cancelIsDefault: cancelIsDefault, keys: false)"), "the key view has the keyboard")
        XCTAssertEqual(T.count(#"PromptButtonStyle\("#, in: confirm), 0)
        XCTAssertEqual(T.count(#"\.keyboardShortcut\("#, in: confirm), 0)
    }

    /// Darni's question on the shared row: the default answer is the filled one, and a press answers.
    func testTheQuestionsButtonsStillAnswer() throws {
        for cancelIsDefault in [false, true] {
            var answers: [String] = []
            let host = mount(DarniConfirm(symbol: "trash", title: "Delete tab group?", message: "Its tabs close.", action: "Delete Group",
                                          cancel: { answers.append("cancel") }, confirm: { answers.append("confirm") },
                                          cancelIsDefault: cancelIsDefault), width: 600, height: 400)
            try T.press("Cancel", in: host)
            try T.press("Delete Group", in: host)
            XCTAssertEqual(answers, ["cancel", "confirm"], "cancel is default \(cancelIsDefault)")
        }
    }

    // MARK: A button that opens a Darni menu

    private struct MenuButtonProbe: View {
        let clicks: () -> Void
        var single = false

        var body: some View {
            DarniMenuButton(label: "Dark mode", menuLabel: "Dark mode, On", click: single ? clicks : nil,
                            items: { [DarniMenuItem("On") {}, DarniMenuItem("Off") {}] }) { Text("Dark mode") }
                .buttonStyle(.plain)
                .padding()
        }
    }

    /// The one button that opens a Darni menu under itself (should 2): the three places that
    /// each held a menu's host and its keys use it, and the pop-up is built on it.
    func testThereIsOneButtonThatOpensADarniMenu() throws {
        let root = DarniMenuTesting.sources.appendingPathComponent("ReArc")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        var holders: [String] = []
        for url in files {
            let path = String(url.path.dropFirst(root.path.count + 1))
            if try DarniMenuTesting.code("ReArc/" + path).contains("DarniMenuHost(opener:") { holders.append(path) }
        }
        XCTAssertEqual(holders, ["DarniMenu/DarniMenuPanel.swift"], "a menu's host is held by the menu's own file only")

        let panel = try DarniMenuTesting.code("ReArc/DarniMenu/DarniMenuPanel.swift")
        let popUp = try T.code("ReArc/DarniMenu/DarniMenuPanel.swift", from: "struct DarniPopUpButton")
        XCTAssertTrue(popUp.contains("DarniMenuButton(label: label, items: {"), "the pop-up is the menu button with its choices")
        XCTAssertFalse(popUp.contains("DarniMenuHost("))
        XCTAssertEqual(T.count(#"\.onKeyPress\(\.(down|up)Arrow\)"#, in: panel), 2, "↓ and ↑ open it, written once")

        XCTAssertEqual(T.count(#"DarniMenuButton\("#, in: try DarniMenuTesting.code("ReArc/Capture/CaptureGalleryView.swift")), 1)
        XCTAssertEqual(T.count(#"DarniMenuButton\("#, in: try DarniMenuTesting.code("ReArc/Sidebar/SiteControlCenterView.swift")), 2)
    }

    func testAMenuButtonOpensItsMenuUnderItsOwnLabelOrTheMenus() throws {
        var clicks = 0
        let host = mount(MenuButtonProbe(clicks: { clicks += 1 }), width: 240, height: 80)
        XCTAssertEqual(DarniMenuTesting.menuHosts(in: host).count, 1)
        try T.press("Dark mode", in: host)
        var menu = try XCTUnwrap(DarniMenuPresenter.shared.state)
        XCTAssertEqual(menu.label, "Dark mode, On", "the open menu says more than the button")
        XCTAssertEqual(DarniMenuTesting.titles(menu.items), ["On", "Off"])
        menu.pick(0)
        XCTAssertNil(DarniMenuPresenter.shared.state)

        let button = try T.button("Dark mode", in: host)
        XCTAssertTrue((button.accessibilityPerformShowMenu?() as Bool?) ?? false, "VoiceOver's Show Menu opens it")
        DarniMenuTesting.settle(host)
        menu = try XCTUnwrap(DarniMenuPresenter.shared.state)
        XCTAssertEqual(DarniMenuTesting.titles(menu.items), ["On", "Off"])
        XCTAssertEqual(clicks, 0)
    }

    /// A control with one thing to do does it at the click, and has no menu to show.
    func testAMenuButtonWithOneThingToDoDoesItAtTheClick() throws {
        var clicks = 0
        let host = mount(MenuButtonProbe(clicks: { clicks += 1 }, single: true), width: 240, height: 80)
        try T.press("Dark mode", in: host)
        XCTAssertEqual(clicks, 1)
        XCTAssertNil(DarniMenuPresenter.shared.state, "no menu opens")
        let button = try T.button("Dark mode", in: host)
        XCTAssertFalse((button.accessibilityPerformShowMenu?() as Bool?) ?? false, "VoiceOver is offered no menu")
        XCTAssertNil(DarniMenuPresenter.shared.state)
        XCTAssertEqual(clicks, 1)
    }

    /// Settings › Profiles › Download location (consistency review of 9f451c7ac..f423c202a,
    /// should 1): its rows are more than choices, so it is the menu button with its own rows
    /// in a Settings pop-up's face. The folder's icon and the off row's reason are kept.
    func testTheDownloadLocationPopUpIsTheMenuButtonInASettingsPopUpsFace() throws {
        let row = try T.code("ReArc/Settings/ProfileSearchEngineViews.swift", from: "struct DownloadLocationRowContent")
        XCTAssertTrue(row.contains("DarniMenuButton(label: DownloadLocationRow.label, items: {"))
        XCTAssertTrue(row.contains("SettingsPopUpLabel(title: title, titleMaxWidth: Self.titleMaxWidth)"))
        for byHand in ["DarniMenuHost(", ".onKeyPress(", "chevron.up.chevron.down", "SettingsColors.button", "accessibilityAction(.showMenu"] {
            XCTAssertFalse(row.contains(byHand), "\(byHand) is the shared button's or the shared face's")
        }
        let chrome = try DarniMenuTesting.code("ReArc/Settings/SettingsChrome.swift")
        XCTAssertTrue(try T.code("ReArc/Settings/SettingsChrome.swift", from: "struct SettingsPopUp<", to: "struct SettingsPopUpLabel")
            .contains("SettingsPopUpLabel(title: options.first { $0.value == selection }?.title ?? \"——\", minWidth: minWidth)"))
        XCTAssertEqual(T.count("chevron\\.up\\.chevron\\.down", in: chrome), 1, "a Settings pop-up's face is drawn in one place")

        var chosen: [DownloadLocationChoice] = []
        let host = mount(SettingsGroup {
            DownloadLocationRowContent(folderName: "Downloads", asks: false, canAsk: false) { chosen.append($0) }
        }.frame(width: 341), width: 341, height: 120)
        let popUp = try T.button(DownloadLocationRow.label, in: host)
        XCTAssertEqual(DarniMenuTesting.value(of: popUp), "Downloads", "VoiceOver reads the choice in effect")
        XCTAssertEqual(DarniMenuTesting.menuHosts(in: host).count, 1)
        try T.press(DownloadLocationRow.label, in: host)
        let menu = try XCTUnwrap(DarniMenuPresenter.shared.state, "a press opens Darni's menu")
        XCTAssertEqual(menu.label, DownloadLocationRow.label)
        XCTAssertEqual(DarniMenuTesting.titles(menu.items), ["Downloads", DownloadLocationMenu.otherTitle, "—", DownloadLocationMenu.askTitle])
        let folder = try DarniMenuTesting.item("Downloads", in: menu.items)
        XCTAssertEqual(folder.systemImage, "folder", "the folder keeps its icon")
        XCTAssertTrue(folder.isChecked)
        let ask = try DarniMenuTesting.item(DownloadLocationMenu.askTitle, in: menu.items)
        XCTAssertFalse(ask.isEnabled)
        XCTAssertEqual(ask.help, "This engine cannot ask where to save a download", "the off row still says why")
        menu.pick(1)
        XCTAssertEqual(chosen, [.other])

        XCTAssertTrue((popUp.accessibilityPerformShowMenu?() as Bool?) ?? false, "VoiceOver's Show Menu opens it too")
        DarniMenuTesting.settle(host)
        XCTAssertNotNil(DarniMenuPresenter.shared.state)
    }

    func testAPopUpListsWhatItOffersBesidesAChoiceUnderALine() {
        var chosen: [Int] = []
        var made = 0
        let items = DarniPopUp.items([(1, "One"), (2, "Two")], selection: 2, unavailable: [2], more: [DarniMenuItem("New…") { made += 1 }]) { chosen.append($0) }
        XCTAssertEqual(DarniMenuTesting.titles(items), ["One", "Two", "—", "New…"])
        XCTAssertTrue(items[1].isChecked)
        XCTAssertFalse(items[1].isEnabled)
        items[0].action()
        items[3].action()
        XCTAssertEqual(chosen, [1])
        XCTAssertEqual(made, 1)
        XCTAssertEqual(DarniMenuTesting.titles(DarniPopUp.items([(1, "One")], selection: 1) { _ in }), ["One"], "no line without more")
    }
}
