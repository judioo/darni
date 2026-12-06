import AppKit

extension NSWindow {
    /// How many windows `ownerChain` looks at, this one included. The deepest chain the
    /// app makes is four (a menu on a popover on a sheet on a window); eight is twice
    /// that, and is the bound the walks had before they shared this (`keyPrivateWindow`,
    /// `DarniQuestions.question(over:)`). A bound, not `while`: AppKit does not promise
    /// that `parent` never leads back, and these are asked on every key and menu update.
    static let ownerChainLimit = 8

    /// This window, then the window it hangs off, and so on up: the window it is a sheet
    /// of (`sheetParent`), else the one it is a child of (`parent`: a popover, a menu, an
    /// overlay). At most `ownerChainLimit` windows, none twice.
    ///
    /// "Whose window is this" is asked of the chain, nearest first: the private window a
    /// key popover belongs to (`keyPrivateWindow`), the question up over a sheet's window
    /// (`DarniQuestions`), the shell's window a front sheet hangs off
    /// (`ChromiumShell.frontWindow`). A new such walk reads this, never its own loop.
    var ownerChain: [NSWindow] {
        var chain: [NSWindow] = [self]
        while chain.count < Self.ownerChainLimit, let owner = chain[chain.count - 1].sheetParent ?? chain[chain.count - 1].parent,
              !chain.contains(where: { $0 === owner }) {
            chain.append(owner)
        }
        return chain
    }
}
