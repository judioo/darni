import AppKit
import SwiftUI
import XCTest
@testable import ReArc
@testable import SidebarModel

/// "When you leave a playing video" (Settings › Advanced) as a Darni pop-up:
/// its choices, their order and titles, the one that is off while the
/// engine has no sidebar video, the check mark, and the keyboard from the
/// button to a choice. `SettingsPopUp` is every Settings pop-up, so the same
/// holds for the others. Nothing is ever on screen (`DarniMenuTesting`).
@MainActor
final class VideoLeaveSettingMenuTests: XCTestCase {

    /// The pane's own rows for the setting, as `AdvancedSettingsPane` builds them.
    private func rows(_ model: BrowserViewModel, choose: @escaping (VideoLeaveMode) -> Void = { _ in }) -> [DarniMenuItem] {
        let options = VideoLeaveMode.options(sidebarVideoAvailable: model.supportsSidebarVideo)
        return DarniPopUp.items(options.map { ($0.mode, $0.title) }, selection: model.effectiveVideoLeaveMode,
                                unavailable: Set(options.filter { !$0.isEnabled }.map(\.mode)), choose: choose)
    }

    private func checked(_ items: [DarniMenuItem]) -> [String] { items.filter(\.isChecked).map(\.title) }
    private func off(_ items: [DarniMenuItem]) -> [String] { items.filter { !$0.isEnabled }.map(\.title) }

    // MARK: The choices

    func testTheChoicesKeepTheirOrderAndTitlesWithSidebarVideo() {
        let f = VideoFixture(.pictureInPicture, sidebarVideo: true)
        let items = rows(f.model)
        XCTAssertEqual(DarniMenuTesting.titles(items), ["Picture in Picture", "In the sidebar", "Controls only"])
        XCTAssertEqual(off(items), [], "every choice can be made")
        XCTAssertEqual(checked(items), ["Picture in Picture"])
        f.model.videoLeaveMode = .sidebar
        XCTAssertEqual(checked(rows(f.model)), ["In the sidebar"])
        f.model.videoLeaveMode = .controlsOnly
        XCTAssertEqual(checked(rows(f.model)), ["Controls only"])
    }

    func testWithoutSidebarVideoThatChoiceStaysInTheListOffAndSaysWhy() {
        let f = VideoFixture(.pictureInPicture, sidebarVideo: false)
        let items = rows(f.model)
        XCTAssertEqual(DarniMenuTesting.titles(items), ["Picture in Picture", "In the sidebar (not available yet)", "Controls only"])
        XCTAssertEqual(off(items), ["In the sidebar (not available yet)"])
        XCTAssertEqual(checked(items), ["Picture in Picture"])
        // A stored "In the sidebar" the engine cannot show: the check is on the mode in effect.
        f.model.videoLeaveMode = .sidebar
        XCTAssertEqual(checked(rows(f.model)), ["Picture in Picture"])
        XCTAssertEqual(f.model.videoLeaveMode.settingDetail(sidebarVideoAvailable: false),
                       "Darni can’t show video in the sidebar yet, so the video moves to a floating window.", "the row's note is unchanged")
    }

    func testAChoiceSetsTheModeAndTheOneThatIsOffCannotBeMade() {
        let f = VideoFixture(.pictureInPicture, sidebarVideo: false)
        let menu = DarniMenuState(label: VideoLeaveMode.settingLabel, items: rows(f.model) { f.model.videoLeaveMode = $0 })
        menu.pick(1)
        XCTAssertEqual(f.model.videoLeaveMode, .pictureInPicture, "\"In the sidebar\" is off")
        XCTAssertFalse(menu.isClosed)
        menu.pick(2)
        XCTAssertEqual(f.model.videoLeaveMode, .controlsOnly)
        XCTAssertEqual(VideoLeaveMode.stored(in: f.model.externalLinkDefaults), .controlsOnly, "and it is stored")
        XCTAssertTrue(menu.isClosed)
    }

    func testAPopUpsRowsForAnyChoices() {
        var chosen: [Int] = []
        let items = DarniPopUp.items([(1, "One"), (2, "Two"), (3, "Three")], selection: 2, unavailable: [3]) { chosen.append($0) }
        XCTAssertEqual(DarniMenuTesting.titles(items), ["One", "Two", "Three"])
        XCTAssertEqual(checked(items), ["Two"])
        XCTAssertEqual(off(items), ["Three"])
        items[0].action()
        XCTAssertEqual(chosen, [1])
        XCTAssertEqual(checked(DarniPopUp.items([(1, "One")], selection: 9) { _ in }), [], "a value that is no choice checks none")
    }

    // MARK: The pane's pop-up

    /// The Advanced pane, and its pop-up as VoiceOver finds it: the setting's
    /// label, with the choice in effect as its value.
    private func pane(_ f: VideoFixture) throws -> (NSView, AnyObject) {
        let host = DarniMenuTesting.mount(AdvancedSettingsPane(model: f.model, capabilities: SettingsCapabilities()),
                                          size: NSSize(width: 684, height: 900), test: self)
        let popUp = AccessibilityTree.elements(labelled: VideoLeaveMode.settingLabel, in: host, maxDepth: 30).first {
            DarniMenuTesting.value(of: $0).map { !$0.isEmpty } ?? false
        }
        return (host, try XCTUnwrap(popUp, "the pop-up has the setting's label"))
    }

    func testVoiceOverReadsTheSettingsLabelAndTheChoiceInEffect() throws {
        let f = VideoFixture(.controlsOnly, sidebarVideo: false)
        let (host, popUp) = try pane(f)
        XCTAssertEqual(DarniMenuTesting.value(of: popUp), "Controls only")
        XCTAssertEqual(DarniMenuTesting.menuHosts(in: host).count, 1, "the pane's one pop-up")
    }

    func testAPressOpensTheDarniMenuOnTheChoiceInEffectAndTheKeysMakeAChoice() throws {
        let f = VideoFixture(.pictureInPicture, sidebarVideo: false)
        let (host, popUp) = try pane(f)
        XCTAssertNil(DarniMenuPresenter.shared.state)
        // Space on the focused button, a click and VoiceOver's press are all the button's press.
        XCTAssertTrue((popUp.accessibilityPerformPress?() as Bool?) ?? false)
        DarniMenuTesting.settle(host)
        let menu = try XCTUnwrap(DarniMenuPresenter.shared.state, "the press opened a Darni menu")
        let panel = try XCTUnwrap(DarniMenuPresenter.shared.panel)
        XCTAssertEqual(menu.label, VideoLeaveMode.settingLabel)
        XCTAssertEqual(DarniMenuTesting.titles(menu.items), ["Picture in Picture", "In the sidebar (not available yet)", "Controls only"])
        XCTAssertEqual(menu.items.map(\.isEnabled), [true, false, true])
        XCTAssertEqual(menu.items.map(\.isChecked), [true, false, false])
        XCTAssertEqual(menu.highlighted, 0, "it opens on the choice in effect")

        // The menu is under its button, leading edges in line, and at least as wide.
        let button = try XCTUnwrap(DarniMenuTesting.menuHosts(in: host).first)
        let onScreen = try XCTUnwrap(button.window).convertToScreen(button.convert(button.bounds, to: nil))
        XCTAssertEqual(panel.frame.minX, onScreen.minX, accuracy: 0.5)
        XCTAssertEqual(panel.frame.maxY, onScreen.minY - DarniMenuMetrics.gap, accuracy: 0.5)
        XCTAssertGreaterThanOrEqual(panel.frame.width, onScreen.width - 0.5)
        XCTAssertFalse(panel.isVisible)

        typealias T = DarniMenuTesting
        panel.sendEvent(T.key(T.down, in: panel))
        XCTAssertEqual(menu.highlighted, 2, "↓ steps over the choice that is off")
        panel.sendEvent(T.key(T.down, in: panel))
        XCTAssertEqual(menu.highlighted, 2)
        panel.sendEvent(T.key(T.returnKey, "\r", in: panel))
        XCTAssertEqual(f.model.videoLeaveMode, .controlsOnly, "Return chose it")
        XCTAssertNil(DarniMenuPresenter.shared.state, "and closed the menu")
        DarniMenuTesting.settle(host)
        let (_, after) = try pane(f)
        XCTAssertEqual(DarniMenuTesting.value(of: after), "Controls only", "the button shows the new choice")
    }

    func testEscapeClosesTheMenuAndLeavesTheSettingAsItWas() throws {
        let f = VideoFixture(.pictureInPicture, sidebarVideo: true)
        let (host, popUp) = try pane(f)
        XCTAssertTrue((popUp.accessibilityPerformShowMenu?() as Bool?) ?? false, "VoiceOver's Show Menu opens it too")
        DarniMenuTesting.settle(host)
        let menu = try XCTUnwrap(DarniMenuPresenter.shared.state)
        let panel = try XCTUnwrap(DarniMenuPresenter.shared.panel)
        XCTAssertEqual(menu.items.map(\.isEnabled), [true, true, true])
        typealias T = DarniMenuTesting
        panel.sendEvent(T.key(T.down, in: panel))
        XCTAssertEqual(menu.highlighted, 1)
        panel.sendEvent(T.key(T.escape, "\u{1B}", in: panel))
        XCTAssertNil(DarniMenuPresenter.shared.state)
        XCTAssertEqual(f.model.videoLeaveMode, .pictureInPicture)
    }

    // MARK: No stock pop-up is left

    func testSettingsPopUpIsADarniPopUpAndTheSettingUsesIt() throws {
        let chrome = try DarniMenuTesting.code("ReArc/Settings/SettingsChrome.swift")
        let start = try XCTUnwrap(chrome.range(of: "struct SettingsPopUp"))
        let end = try XCTUnwrap(chrome.range(of: "struct SettingsPage"))
        let popUp = String(chrome[start.lowerBound ..< end.lowerBound])
        XCTAssertEqual(DarniMenuTesting.stockMenus(in: popUp), [], "SettingsPopUp")
        XCTAssertFalse(popUp.contains("Toggle("), "nor a stock menu's check mark items")
        XCTAssertTrue(popUp.contains("DarniPopUpButton("))

        // The setting's row in the Advanced pane, from its label to the next row.
        let settings = try DarniMenuTesting.code("ReArc/Settings/SettingsView.swift")
        let row = try XCTUnwrap(settings.range(of: "SettingsLabeledRow(label: VideoLeaveMode.settingLabel"))
        let next = try XCTUnwrap(settings.range(of: "SettingsSwitchRow(label: \"Match toolbar to website colours\"", range: row.upperBound ..< settings.endIndex))
        let setting = String(settings[row.lowerBound ..< next.lowerBound])
        XCTAssertTrue(setting.contains("SettingsPopUp(label: VideoLeaveMode.settingLabel"))
        XCTAssertEqual(DarniMenuTesting.stockMenus(in: setting), [], "the setting's row")
    }

    // MARK: The look

    func testTheSettingsMenuIsDrawnInLightAndDark() throws {
        for sidebarVideo in [false, true] {
            let f = VideoFixture(sidebarVideo ? .sidebar : .pictureInPicture, sidebarVideo: sidebarVideo)
            for dark in [false, true] {
                let items = rows(f.model)
                let menu = DarniMenuState(label: VideoLeaveMode.settingLabel, items: items, highlighted: items.firstIndex(where: \.isChecked))
                let rep = try DarniMenuTesting.picture(of: menu, minWidth: 150, dark: dark)
                try DarniMenuTesting.keep(rep, "video-setting-\(sidebarVideo ? "sidebar-video" : "no-sidebar-video")-\(dark ? "dark" : "light")")
                XCTAssertEqual(rep.size.height, 3 * DarniMenuMetrics.rowHeight + 2 * DarniMenuMetrics.padding + 40, accuracy: 2)
            }
        }
        // The row and its button, as the pane draws them.
        let f = VideoFixture(.pictureInPicture, sidebarVideo: false)
        for dark in [false, true] {
            let host = DarniMenuTesting.mount(AdvancedSettingsPane(model: f.model, capabilities: SettingsCapabilities()),
                                              size: NSSize(width: 684, height: 620), dark: dark, test: self)
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            try DarniMenuTesting.keep(rep, "video-setting-pane-\(dark ? "dark" : "light")")
        }
    }
}
