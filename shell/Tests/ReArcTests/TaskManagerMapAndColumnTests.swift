import AppKit
import XCTest
@testable import ReArc
@testable import SidebarModel

/// The memory map's process labels and the Idle column, in the real fonts
/// (Darni 1485: "Frame · recaptcha.net 33.7 MB" ran into its neighbour, and
/// "Not opened in Darni" was cut to "Not opened in Da…"). Sites are invented.
@MainActor
final class TaskManagerMapAndColumnTests: XCTestCase {
    private let mb: UInt64 = 1 << 20

    private func member(_ pid: Int32, _ title: String, _ megabytes: Double, kind: TaskManagerTask.Kind = .subframe) -> TaskManagerStack.Member {
        TaskManagerStack.Member(task: TaskManagerTask(id: "\(pid)", title: title, icon: .frame, kind: kind), pid: pid, processKind: .renderer,
                                profile: "", memoryFootprint: UInt64(megabytes * Double(mb)), usage: TaskManagerUsage(), isKillable: true,
                                sharedBy: 1)
    }

    func testAMapTileLabelsOnlyTheProcessesItHasRoomFor() {
        let news = TaskManagerStack(
            id: "tab/1", kind: .tab, title: "Tab: News", name: "News", icon: .tab(1), profile: "",
            members: [member(10, "Page: https://news.example", 110, kind: .tab), member(11, "Subframe: https://captcha.example", 33.7),
                      member(12, "Subframe: https://pay.example", 30.6), member(13, "Subframe: https://tiny.example", 0.8)]
        )
        // The size of the NPR tile in the clip, a small one, and a large one.
        for size in [CGSize(width: 258, height: 330), CGSize(width: 120, height: 90), CGSize(width: 700, height: 500)] {
            let parts = TaskManagerMapTile.memberParts(news, in: size)
            XCTAssertEqual(parts.count, 4)
            for part in parts {
                XCTAssertFalse(part.name.isEmpty, "every part keeps its name for its tooltip and VoiceOver")
                guard let label = part.label else { continue }
                let rect = TaskManagerTreemap.labelRect(label, in: part.rect, lineHeight: TaskManagerMapTile.memberLineHeight,
                                                        measure: TaskManagerMapTile.measure)
                XCTAssertTrue(part.rect.contains(rect), "\(label) inside its own part at \(size)")
                for other in parts where other.id != part.id {
                    XCTAssertFalse(other.rect.intersects(rect.insetBy(dx: 0.01, dy: 0.01)), "\(label) over \(other.name) at \(size)")
                }
            }
        }
        // The large tile names its frames with their figures; the tiny frame stays unlabelled.
        let large = TaskManagerMapTile.memberParts(news, in: CGSize(width: 700, height: 500))
        XCTAssertEqual(large.first { $0.id == "11" }?.label, "Frame · captcha.example 33.7 MB")
        XCTAssertNil(large.first { $0.id == "13" }?.label)
        XCTAssertEqual(large.first { $0.id == "13" }?.name, "Frame · tiny.example 819 KB")
    }

    func testTheIdleColumnFitsItsCellsAtItsDefaultWidth() {
        // The figure cell's font and insets (`TaskManagerFigureCell`).
        let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        func width(_ text: String) -> CGFloat { NSAttributedString(string: text, attributes: [.font: font]).size().width }
        let column = TaskManagerMetrics.width(of: .idle).ideal
        let room = column - 2 * TaskManagerMetrics.cellInset
        for text in [TaskManagerHelp.notOpened, "3 d – 14 d", "23 h 59 min", "Now", "< 1 min"] {
            XCTAssertLessThanOrEqual(width(text), room, "\"\(text)\" fits the Idle column (\(column) pt)")
        }
        XCTAssertGreaterThan(width(TaskManagerHelp.notOpenedInDarni), room, "the old text did not: why the cell says it short")
    }

    func testTheSparePagesAreNamedUntilTheyAreUsed() {
        let host = EngineHost(), profile = UUID()
        XCTAssertTrue(host.spares.isEmpty)
        host.prepareTransientEngines(profileID: profile)
        XCTAssertEqual(host.spares.values.sorted(), ["Little Darni", "Peek"])
        let littleDarni = host.takePreparedLittleArc(profileID: profile)!
        XCTAssertNil(host.spareName(forShellID: littleDarni), "in use: its page is a Little Darni window's")
        let peek = host.ephemeralEngine(profileID: profile)
        XCTAssertNil(host.spareName(forShellID: peek.id))
        XCTAssertTrue(host.spares.isEmpty)
        host.removeLittleArc(littleDarni, profileID: profile)
        host.removeEphemeral(id: peek.id, profileID: profile)
    }
}
