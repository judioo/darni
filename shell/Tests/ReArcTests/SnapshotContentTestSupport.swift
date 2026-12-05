import SidebarModel

extension SidebarSnapshot {
    /// The sidebar's content alone: this snapshot without the journal's bookkeeping
    /// (`lastFlushedSequence`, `journalPersistedTail`).
    ///
    /// A test that means "the sidebar is as it was" compares this, not the whole snapshot. A
    /// model with a sync pipeline flushes its journal on a timer of its own, about half a
    /// second after an edit. A flush moves `lastFlushedSequence` up and empties the tail, and
    /// changes nothing of the sidebar. Two whole snapshots taken either side of a flush differ,
    /// so such a test failed whenever the flush fell between them
    /// (`OnboardingSyncGatingTests`, 2026-12-05: 0 and one entry before, 1 and none after).
    ///
    /// A test of a plain store with no pipeline, or one that means the journal too (a restore
    /// from a file, "nothing changed, the journal included"), compares whole snapshots.
    var contentOnly: SidebarSnapshot {
        var content = self
        content.lastFlushedSequence = 0
        content.journalPersistedTail = []
        return content
    }
}
