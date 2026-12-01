import Foundation
import Observation
import SidebarModel
import SwiftUI

/// One tab's page on its way back after an unload.
struct PageReturn {
    /// When the page may be drawn (`PeekPageCover`: the same waits a Peek's card keeps).
    var cover = PeekPageCover()
    var timer: DispatchWorkItem?
    /// The engine has been seen loading: a later "not loading" is the end of this load.
    var sawLoading = false
}

/// A tab's page coming back after an unload is not drawn until it has drawn
/// something itself.
///
/// Choosing an unloaded tab puts its page's view in the window at once, and
/// the engine's view is blank white until the page that is loading again has
/// drawn its first frame: about 0.1 s of white before the page came back
/// (1615 clips, point 6), on a window that was blank in the space's colour
/// until then. Now the view is in the window as before (a page draws only
/// when it is shown) but is not drawn: the card's own fill stays, as the
/// blank window had it, with the page's load bar over it. The page shows at
/// its first paint, which the engine reports (`FirstPaintReporting`).
///
/// It cannot stay undrawn: the waits are `PeekPageCover`'s (a little after the
/// load ended with no paint reported, `PeekPageCover.limit` at the latest), a
/// crashed page shows its own notice at once, and an engine that cannot report
/// a paint (WebKit) is never held back.
extension BrowserViewModel {
    /// False while the tab's page is coming back and has drawn nothing yet.
    func isPageReturning(_ id: Tab.ID) -> Bool { pagesReturning.contains(id) }

    /// The tab was unloaded and is shown again (`loadSelectedIfNeeded`).
    func beginPageReturn(_ id: Tab.ID, engine: any WebEngine) {
        guard pageReturns[id] == nil, let reporter = engine as? FirstPaintReporting,
              reporter.reportsFirstPaint(of: engine.currentURL ?? store.tab(withID: id)?.url) else { return }
        var state = PageReturn()
        state.cover.pageShown(at: peekCoverClock())
        state.sawLoading = engine.isLoading
        pageReturns[id] = state
        pagesReturning.insert(id)
        reporter.onFirstPaint = { [weak self] in self?.pageReturnPainted(id) }
        watchPageReturn(id, engine: engine)
        refreshPageReturn(id)
    }

    /// The page shows from now on: it has drawn, a wait ran out, or it has gone.
    func endPageReturn(_ id: Tab.ID) {
        guard let state = pageReturns.removeValue(forKey: id) else { return }
        state.timer?.cancel()
        pagesReturning.remove(id)
        pageReturnLifts[id] = state.cover.lift
        if let reporter = liveEngine(for: id) as? FirstPaintReporting, reporter.onFirstPaint != nil { reporter.onFirstPaint = nil }
    }

    /// The returning page drew something.
    func pageReturnPainted(_ id: Tab.ID) {
        guard pageReturns[id] != nil else { return }
        pageReturns[id]?.cover.painted()
        refreshPageReturn(id)
    }

    /// The returning page's engine started or ended a load, or lost its renderer.
    func pageReturnLoadChanged(_ id: Tab.ID, engine: any WebEngine) {
        guard var state = pageReturns[id] else { return }
        // A crashed page has a notice to show, and will draw nothing.
        if engine.isCrashed { return endPageReturn(id) }
        if engine.isLoading {
            state.sawLoading = true
        } else if state.sawLoading {
            state.cover.loadEnded(at: peekCoverClock())
        }
        pageReturns[id] = state
        refreshPageReturn(id)
    }

    /// Brings the tab's wait up to the clock: the page shows when it is over, else the next wake-up is set.
    func refreshPageReturn(_ id: Tab.ID) {
        guard var state = pageReturns[id] else { return }
        let now = peekCoverClock()
        state.cover.advance(to: now)
        state.timer?.cancel()
        state.timer = nil
        if state.cover.phase(at: now) == .clear {
            pageReturns[id] = state
            return endPageReturn(id)
        }
        if let next = state.cover.nextChange(after: now) {
            let timer = DispatchWorkItem { [weak self] in self?.refreshPageReturn(id) }
            state.timer = timer
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0, next - now), execute: timer)
        }
        pageReturns[id] = state
    }

    /// Follows the engine's loading and crashed states while the page is on its way back.
    private func watchPageReturn(_ id: Tab.ID, engine: any WebEngine) {
        withObservationTracking {
            _ = engine.isLoading
            _ = engine.isCrashed
        } onChange: { [weak self, weak engine] in
            DispatchQueue.main.async {
                guard let self, let engine, self.pageReturns[id] != nil else { return }
                self.pageReturnLoadChanged(id, engine: engine)
                self.watchPageReturn(id, engine: engine)
            }
        }
    }
}

extension View {
    /// A tab's page, not drawn while it comes back from an unload and has drawn nothing yet
    /// (`BrowserViewModel.isPageReturning`). Its view stays in the window, since a page
    /// draws only when it is shown; what is behind it shows, and it takes no click.
    func pageReturnVeil(_ model: BrowserViewModel, tabID: UUID) -> some View {
        let returning = model.isPageReturning(tabID)
        return opacity(returning ? 0 : 1).allowsHitTesting(!returning)
    }
}
