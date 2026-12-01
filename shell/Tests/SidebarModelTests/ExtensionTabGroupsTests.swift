import XCTest
@testable import SidebarModel

/// tab/116 (security PRE-extension-tab-groups.md): titles, colours, the creator mark, the sync
/// hold-back and the handover.
final class ExtensionTabGroupsTests: XCTestCase {
    func testTitlesLoseControlBidiAndZeroWidthCharactersAndStopAt64() {
        XCTAssertEqual(ExtensionTabGroupText.title("Claude\nwork\u{7}"), "Claudework")
        XCTAssertEqual(ExtensionTabGroupText.title("pay\u{202E}lmth.exe"), "paylmth.exe", "no right-to-left override")
        XCTAssertEqual(ExtensionTabGroupText.title("a\u{2066}b\u{2069}c\u{200B}d\u{FEFF}"), "abcd", "no isolate, no zero-width")
        XCTAssertEqual(ExtensionTabGroupText.title(String(repeating: "x", count: 100)).count, 64)
        XCTAssertEqual(ExtensionTabGroupText.title("  Agent  "), "Agent")
    }

    func testColoursAreChromiumsNineAndAnythingElseIsGrey() {
        XCTAssertEqual(ExtensionTabGroupText.color(chromiumIndex: 0), .grey)
        XCTAssertEqual(ExtensionTabGroupText.color(chromiumIndex: 8), .orange)
        XCTAssertEqual(ExtensionTabGroupText.color(chromiumIndex: 9), .grey)
        XCTAssertEqual(ExtensionTabGroupText.color(chromiumIndex: .max), .grey)
        for color in TabGroupColor.allCases {
            XCTAssertEqual(ExtensionTabGroupText.color(chromiumIndex: ExtensionTabGroupText.chromiumIndex(color)), color)
        }
    }

    private func store() -> SidebarStore {
        SidebarStore(spaces: [Space(name: "Personal", sortRank: "a"), Space(name: "Work", sortRank: "b")])
    }

    private func extensionGroup(in store: SidebarStore) throws -> (TabGroupReference, Tab) {
        let tab = store.addTab(kind: .today, title: "Agent page", url: URL(string: "https://example.com/agent")!, in: store.activeSpaceID)
        let reference = try XCTUnwrap(store.createTabGroup(name: "Agent", in: store.activeSpaceID, containing: [tab.id]))
        var group = try XCTUnwrap(store.tabGroup(withID: reference.groupID))
        group.extensionOwnerID = "fcoeoabgfenejglbffodgkkbkcdhcgfn"
        store.writeTabGroup(group)
        return (reference, tab)
    }

    func testAnExtensionGroupAndItsTabsMakeNoSyncRecordUntilHandover() throws {
        let store = store()
        let (reference, tab) = try extensionGroup(in: store)
        var records = SidebarSyncProjection.extract(store.makeSnapshot())
        XCTAssertNil(records[SyncRecordKind.tabGroup.recordName(for: reference.groupID)], "no group record")
        XCTAssertNil(records[SyncRecordKind.item.recordName(for: tab.id)], "no tab record")
        XCTAssertFalse(records.keys.contains { $0.contains(reference.id.uuidString.lowercased()) || $0.contains(reference.id.uuidString) },
                       "no row record")

        // Handover by sharing into another space: it syncs as any group from now on.
        var handedOver: [(TabGroup.ID, String)] = []
        store.onExtensionGroupHandedOver = { handedOver.append(($0, $1)) }
        let work = try XCTUnwrap(store.spaces.first { $0.name == "Work" })
        _ = store.addTabGroup(reference.groupID, to: work.id)
        XCTAssertEqual(handedOver.map(\.1), ["fcoeoabgfenejglbffodgkkbkcdhcgfn"])
        XCTAssertNil(store.tabGroup(withID: reference.groupID)?.extensionOwnerID, "the person's for good")
        records = SidebarSyncProjection.extract(store.makeSnapshot())
        XCTAssertNotNil(records[SyncRecordKind.tabGroup.recordName(for: reference.groupID)])
    }

    func testATabThePersonPinsOutOfTheGroupSyncsAndTheGroupStaysHeldBack() throws {
        let store = store()
        let (reference, tab) = try extensionGroup(in: store)
        let other = try XCTUnwrap(store.addTab(toGroup: reference.groupID, title: "Agent page 2", url: URL(string: "https://example.com/agent2")!))
        var handedOver = 0
        store.onExtensionGroupHandedOver = { _, _ in handedOver += 1 }
        XCTAssertTrue(store.moveItem(tab.id, to: .section(spaceID: store.activeSpaceID, section: .pinned), index: 0))
        let records = SidebarSyncProjection.extract(store.makeSnapshot())
        XCTAssertNotNil(records[SyncRecordKind.item.recordName(for: tab.id)], "a pinned tab syncs: the person's act")
        XCTAssertNil(records[SyncRecordKind.item.recordName(for: other.id)], "the group's other tab does not")
        XCTAssertNil(records[SyncRecordKind.tabGroup.recordName(for: reference.groupID)], "the group stays held back")
        XCTAssertEqual(handedOver, 0)
        XCTAssertNotNil(store.tabGroup(withID: reference.groupID)?.extensionOwnerID)
    }

    func testPinningTheGroupHandsItOver() throws {
        let store = store()
        let (reference, _) = try extensionGroup(in: store)
        var handedOver = 0
        store.onExtensionGroupHandedOver = { _, _ in handedOver += 1 }
        XCTAssertTrue(store.moveItem(reference.id, to: .section(spaceID: store.activeSpaceID, section: .pinned), index: 0))
        XCTAssertEqual(handedOver, 1)
        XCTAssertNil(store.tabGroup(withID: reference.groupID)?.extensionOwnerID)
        // A second handover does nothing.
        store.handOverExtensionGroup(reference.groupID)
        XCTAssertEqual(handedOver, 1)
    }

    func testTheCreatorMarkIsKeptLocally() throws {
        let store = store()
        let (reference, _) = try extensionGroup(in: store)
        let data = try JSONEncoder().encode(try XCTUnwrap(store.tabGroup(withID: reference.groupID)))
        let decoded = try JSONDecoder().decode(TabGroup.self, from: data)
        XCTAssertEqual(decoded.extensionOwnerID, "fcoeoabgfenejglbffodgkkbkcdhcgfn")
        // An older group (no key) is the person's.
        let old = #"{"id":"\#(UUID().uuidString)","profileID":"\#(UUID().uuidString)","name":"x","color":"grey","tabs":[]}"#
        XCTAssertNil(try JSONDecoder().decode(TabGroup.self, from: Data(old.utf8)).extensionOwnerID)
    }
}
