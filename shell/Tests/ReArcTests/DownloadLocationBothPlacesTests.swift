import AppKit
import SwiftUI
import XCTest
@testable import ReArc
@testable import SidebarModel

/// Consistency's should 2 (review of 9f451c7ac..f423c202a): the downloads
/// tray's folder menu and Settings › Profiles › Download location set the
/// same option, and did it differently. The tray's was a stock menu:
/// Change Download Folder… left Ask on, where Other… in Settings turns it
/// off. Both now open the model's rows (`DownloadLocationMenu`) as a Darni
/// menu and act through `DownloadsController.chooseLocation`.
@MainActor
final class DownloadLocationBothPlacesTests: XCTestCase {
    private final class Backend: DownloadBackend {
        var asks: [Bool] = []
        var directories: [URL] = []
        func perform(_ action: DownloadAction, id: String) -> Bool { false }
        func directoryChanged(_ directory: URL) { directories.append(directory) }
        func askWhereToSaveChanged(_ ask: Bool) { asks.append(ask) }
    }

    private enum Place: CaseIterable {
        case settings, tray

        /// The place's menu as it opens now.
        func items(_ controller: DownloadsController) -> [DarniMenuItem] {
            switch self {
            case .settings: return DownloadLocationMenu.items(for: controller)
            case .tray: return DownloadLocationMenu.trayItems(for: controller)
            }
        }
    }

    private struct Outcome: Equatable {
        var directory: String
        var asks: Bool
        var engineAsks: Bool?
        var engineDirectory: String?
        var saved: String
    }

    /// One place's controller, its engine and its file.
    private final class Setup {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("should-2-\(UUID().uuidString)/Downloads.json")
        let backend = Backend()
        let controller: DownloadsController
        var picked: URL?

        init(start: URL) {
            controller = DownloadsController(fileURL: file)
            controller.chromium = backend
            controller.setDirectory(start)
            controller.pickDirectory = { [unowned self] _ in self.picked }
        }
    }

    private func outcome(_ setup: Setup) throws -> Outcome {
        setup.controller.save()
        let saved = DownloadListFile.load(from: setup.file)
        return Outcome(directory: setup.controller.directory.path, asks: setup.controller.askWhereToSave, engineAsks: setup.backend.asks.last,
                       engineDirectory: setup.backend.directories.last?.path,
                       saved: "\(saved.directory ?? "nil") ask=\(String(describing: saved.askWhereToSave))")
    }

    /// Picks the row with `title` in the place's menu, as a click on it does.
    private func choose(_ title: String, in place: Place, _ setup: Setup, file: StaticString = #filePath, line: UInt = #line) throws {
        let item = try XCTUnwrap(place.items(setup.controller).first { !$0.isSeparator && $0.title == title },
                                 "no row \(title) in the \(place) menu", file: file, line: line)
        XCTAssertTrue(item.isEnabled, "\(title) is off in the \(place) menu", file: file, line: line)
        item.action()
    }

    private let start = FileManager.default.temporaryDirectory.appendingPathComponent("should-2-start", isDirectory: true)
    private let other = FileManager.default.temporaryDirectory.appendingPathComponent("should-2-other", isDirectory: true)

    /// Every walk through the choices, done once in Settings and once in the
    /// tray: the folder, whether Darni asks, what the engine was told and
    /// what is saved are the same after each step.
    func testTheSameChoicesInSettingsAndInTheTrayLeaveTheSameSettings() throws {
        enum Step: String { case folder, askEveryTime, otherPicks, otherCancels }
        let walks: [[Step]] = [
            [.askEveryTime, .otherPicks],                  // the case that differed: a folder chosen while Darni asks
            [.askEveryTime, .otherCancels],
            [.askEveryTime, .folder],
            [.otherPicks, .askEveryTime, .folder],
            [.folder, .otherPicks, .askEveryTime, .otherPicks, .askEveryTime],
        ]
        for walk in walks {
            let settings = Setup(start: start)
            let tray = Setup(start: start)
            XCTAssertEqual(try outcome(settings), try outcome(tray))
            for step in walk {
                for (place, setup) in [(Place.settings, settings), (Place.tray, tray)] {
                    let folder = DownloadLocationMenu.folderTitle(DownloadLocationText.folderName(setup.controller.directory))
                    switch step {
                    case .folder: try choose(folder, in: place, setup)
                    case .askEveryTime: try choose(DownloadLocationMenu.askTitle, in: place, setup)
                    case .otherPicks:
                        setup.picked = other
                        try choose(DownloadLocationMenu.otherTitle, in: place, setup)
                    case .otherCancels:
                        setup.picked = nil
                        try choose(DownloadLocationMenu.otherTitle, in: place, setup)
                    }
                }
                XCTAssertEqual(try outcome(settings), try outcome(tray), "after \(step.rawValue) in \(walk.map(\.rawValue))")
            }
        }
        // The case itself, spelled out: Darni asks, then a folder is chosen in the tray. Ask goes off, as in Settings.
        let tray = Setup(start: start)
        try choose(DownloadLocationMenu.askTitle, in: .tray, tray)
        XCTAssertTrue(tray.controller.askWhereToSave)
        tray.picked = other
        try choose(DownloadLocationMenu.otherTitle, in: .tray, tray)
        XCTAssertEqual(tray.controller.directory, other.standardizedFileURL)
        XCTAssertFalse(tray.controller.askWhereToSave, "a folder chosen in the tray left Ask on")
        XCTAssertEqual(tray.backend.asks.last, false)
    }

    /// The tray's menu is Show Download Folder, a line, and Settings' rows: the same titles, checks and symbols.
    func testTheTraysMenuIsShowFolderAndThenSettingsRows() throws {
        func face(_ item: DarniMenuItem) -> String {
            item.isSeparator ? "—" : "\(item.isChecked ? "✓" : " ")\(item.title)|\(item.systemImage ?? "")|\(item.isEnabled)|\(item.help ?? "")"
        }
        for (asks, canAsk) in [(false, true), (true, true), (true, false)] {
            let controller = DownloadsController(fileURL: nil)
            controller.setDirectory(start)
            controller.canAskWhereToSave = canAsk
            controller.askWhereToSave = asks
            let settings = DownloadLocationMenu.items(for: controller).map(face)
            let tray = DownloadLocationMenu.trayItems(for: controller).map(face)
            XCTAssertEqual(Array(tray.prefix(2)), [" \(DownloadLocationMenu.showFolderTitle)||true|", "—"])
            XCTAssertEqual(Array(tray.dropFirst(2)), settings, "asks \(asks), can ask \(canAsk)")
            // And both are the model's rows, in order.
            let rows = DownloadLocationMenu.rows(folderName: "should-2-start", asks: asks, canAsk: canAsk)
            XCTAssertEqual(DownloadLocationMenu.items(for: controller).filter { !$0.isSeparator }.map(\.title), rows.map(\.title))
            XCTAssertEqual(DownloadLocationMenu.items(for: controller).filter { !$0.isSeparator }.map(\.isChecked), rows.map(\.isChecked))
            XCTAssertEqual(DownloadLocationMenu.items(for: controller).filter { !$0.isSeparator }.map(\.isEnabled), rows.map(\.isEnabled))
        }
        // Show Download Folder is the tray's alone, and it changes nothing.
        let setup = Setup(start: start)
        let before = try outcome(setup)
        final class Workspace: NSWorkspace {
            var shown: [[URL]] = []
            override func activateFileViewerSelecting(_ fileURLs: [URL]) { shown.append(fileURLs) }
        }
        let workspace = Workspace()
        let revealing = DownloadsController(fileURL: nil, workspace: workspace)
        revealing.setDirectory(start)
        try XCTUnwrap(DownloadLocationMenu.trayItems(for: revealing).first).action()
        XCTAssertEqual(workspace.shown, [[start.standardizedFileURL]])
        XCTAssertEqual(try outcome(setup), before)
    }

    /// The tray's header, laid out off screen and read through accessibility:
    /// one Darni menu button named Download location, whose value is the
    /// choice in effect, and none of the stock menu's items. A press opens a
    /// Darni menu of the rows above.
    func testTheTraysFolderButtonOpensADarniMenu() throws {
        let controller = DownloadsController(fileURL: nil)
        controller.setDirectory(start)
        let source = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/ReArc/Downloads/DownloadsTrayView.swift"), encoding: .utf8)
        XCTAssertTrue(source.contains("DarniMenuButton(label: DownloadLocationMenu.label, items: { DownloadLocationMenu.trayItems(for: downloads) })"))
        XCTAssertFalse(source.contains(" Menu {"), "a stock menu in the downloads tray")
        XCTAssertFalse(source.contains("Toggle("), "a stock menu's switch in the downloads tray")

        func texts() -> [String] {
            Build1164TestSupport.accessibilityTexts(of: DownloadsTrayHeader(downloads: controller).frame(width: 340), size: NSSize(width: 340, height: 60))
        }
        var read = texts()
        XCTAssertTrue(read.contains(DownloadLocationMenu.label), "\(read)")
        XCTAssertTrue(read.contains("should-2-start"), "the button's value is the folder while Darni saves without asking: \(read)")
        XCTAssertTrue(read.contains("Downloads are saved to should-2-start"), "its tooltip names the folder: \(read)")
        for stock in ["Change Download Folder…", "Ask Where to Save Each File"] {
            XCTAssertFalse(read.contains(stock), "\(stock) was the stock menu's")
        }
        controller.chooseLocation(.askEveryTime)
        read = texts()
        XCTAssertTrue(read.contains(DownloadLocationMenu.askTitle), "the button's value is Ask every time while Darni asks: \(read)")
        XCTAssertFalse(read.contains { $0.hasPrefix("/") }, "the folder is named, not located: \(read)")
    }
}
