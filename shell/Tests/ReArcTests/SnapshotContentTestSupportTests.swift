import Foundation
import Testing
@testable import SidebarModel

/// `SidebarSnapshot.contentOnly`: equal across a journal flush, different when the sidebar is.
struct SnapshotContentTestSupportTests {
    @Test func aFlushOfTheJournalLeavesTheContentEqual() {
        let store = SidebarStore()
        _ = store.addTab(kind: .pinned, title: "Pinned", url: URL(string: "https://pinned.test/")!)
        let before = store.makeSnapshot()
        #expect(!before.journalPersistedTail.isEmpty, "the edit is in the journal's tail, not flushed yet")

        store.mutationJournal.markFlushed(upTo: before.journalPersistedTail.map(\.sequence).max() ?? 0)
        let after = store.makeSnapshot()
        #expect(after != before, "the whole snapshots differ: this is what failed")
        #expect(after.lastFlushedSequence > before.lastFlushedSequence && after.journalPersistedTail.isEmpty)
        #expect(after.contentOnly == before.contentOnly, "the sidebar is as it was")
    }

    @Test func aChangeOfTheSidebarIsStillADifference() {
        let store = SidebarStore()
        let tab = store.addTab(kind: .pinned, title: "Pinned", url: URL(string: "https://pinned.test/")!)
        let before = store.makeSnapshot()
        store.updateTab(tab.id, title: "Renamed by its page")
        #expect(store.makeSnapshot().contentOnly != before.contentOnly)
        _ = store.addTab(kind: .today, title: "Another", url: URL(string: "https://another.test/")!)
        #expect(store.makeSnapshot().contentOnly != before.contentOnly)
    }

    @Test func onlyTheJournalsTwoFieldsAreLeftOut() {
        let store = SidebarStore()
        _ = store.addTab(kind: .pinned, title: "Pinned", url: URL(string: "https://pinned.test/")!)
        let whole = store.makeSnapshot()
        var expected = whole
        expected.lastFlushedSequence = 0
        expected.journalPersistedTail = []
        #expect(whole.contentOnly == expected)
        #expect(whole.contentOnly.tabsByID == whole.tabsByID && whole.contentOnly.spaces == whole.spaces)
    }
}
