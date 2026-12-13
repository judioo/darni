import AppKit
import XCTest
@testable import ReArc
@testable import SidebarModel

/// Return in a Little Darni window's address field opens exactly what was
/// typed, by the command bar's rule (`URLEntry.classify`). The field used to
/// show a site the text began and Return opened that site: "inst" went to
/// instagram.com, and nothing searched for "inst" (the command bar's fault
/// of 2026-12-13, in this field too).
@MainActor
final class LittleDarniAddressTypedTests: XCTestCase {
    private typealias Engine = LoadStoredPageTests.PendingEngine

    func testReturnOpensWhatWasTyped() throws {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darni-little-typed-\(UUID().uuidString)")
        let model = BrowserViewModel(store: store, persistence: SidebarFilePersistence(fileURL: directory.appendingPathComponent("sidebar.json")),
                                     syncEngine: LocalSyncEngine(), faviconStore: FaviconStore(directory: nil))
        model.externalLinkDefaults = UserDefaults(suiteName: "darni-little-typed-\(UUID().uuidString)")!
        var engines: [Engine] = []
        model.engineHost.makeEngineForTesting = { _, _, _, _ in
            let engine = Engine(url: URL(string: "about:blank")!)
            engines.append(engine)
            return engine
        }
        // The site "inst" begins is in this profile's history.
        for _ in 0 ..< 5 {
            model.visitHistory.recordVisit(url: URL(string: "https://www.instagram.com/")!, title: "Instagram",
                                           at: Date().addingTimeInterval(-3600), profileID: store.activeProfileID)
        }
        let record = model.openBlankLittleArc()
        let search = try XCTUnwrap(model.searchProvider.searchURL(for: "inst"))
        XCTAssertTrue(model.navigateLittleArc(record.id, to: "inst"))
        XCTAssertEqual(model.store.littleArcWindow(withID: record.id)?.url, search, "\"inst\" is searched for")
        XCTAssertTrue(model.navigateLittleArc(record.id, to: "localhost:3000"))
        XCTAssertEqual(model.store.littleArcWindow(withID: record.id)?.url.absoluteString, "http://localhost:3000")
        XCTAssertTrue(model.navigateLittleArc(record.id, to: "instagram.com"))
        XCTAssertEqual(model.store.littleArcWindow(withID: record.id)?.url.absoluteString, "https://instagram.com")
        XCTAssertFalse(engines.flatMap(\.loads).contains { $0.host() == "www.instagram.com" }, "never the site the text began")
    }

    /// The field hands Return its own text, and has nothing to add to it.
    func testTheFieldSubmitsItsOwnTextAndCompletesNothing() throws {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/ReArc/LittleArc/LittleArcWindowView.swift")
        let text = try String(contentsOf: source, encoding: .utf8)
        XCTAssertTrue(text.contains("model.navigateLittleArc(windowID, to: addressText)"), "Return opens the field's own text")
        XCTAssertFalse(text.contains("DomainCompletion"), "nothing is filled in after the typed text")
        XCTAssertFalse(text.contains("suffix"), "and nothing is added to it on Return")
    }
}
