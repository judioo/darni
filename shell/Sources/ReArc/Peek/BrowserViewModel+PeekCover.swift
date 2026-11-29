import Foundation
import SidebarModel

/// The open Peek's cover over its page until the page has drawn something
/// (`PeekPageCover`): a page that has drawn nothing is a blank white view.
/// The engine's commits and first paint and the card's own timing feed it;
/// `peekCoverPhase` is what the card draws.
extension BrowserViewModel {
    /// A Peek opened on `engine`: its page is covered until it draws.
    func beginPeekCover(engineID: UUID, engine: any WebEngine) {
        peekCoverTimer?.cancel()
        peekCoverTimer = nil
        peekCover = PeekPageCover()
        peekCoverPhase = .plain
        (engine as? FirstPaintReporting)?.onFirstPaint = { [weak self] in self?.peekPagePainted(engineID: engineID) }
    }

    /// The Peek closed or its page moved into a tab: nothing is covered and
    /// its engine stops looking for a paint.
    func endPeekCover() {
        peekCoverTimer?.cancel()
        peekCoverTimer = nil
        stopPeekPaintReports()
        peekCover = PeekPageCover()
        if peekCoverPhase != .clear { peekCoverPhase = .clear }
    }

    /// What the Peek's card draws over its page now. Never over a prompt of
    /// the page (a sign-in ask, a dialog): those are drawn on the page and
    /// must be seen and answered, and a load can wait for one.
    var peekCoverShown: PeekPageCover.Phase {
        peekEngine?.pagePrompts.hasPendingPrompt == true ? .clear : peekCoverPhase
    }

    /// The page went into the Peek's card (the card is full size).
    func peekPageShown(engineID: UUID) {
        changePeekCover(engineID: engineID) { cover, now in cover.pageShown(at: now) }
    }

    /// The Peek's engine committed a document (`isLoading`) or ended its load.
    func peekPageNavigated(engineID: UUID, url: URL?, isLoading: Bool) {
        let reportsPaint = (peekEngine as? FirstPaintReporting)?.reportsFirstPaint(of: url) ?? false
        changePeekCover(engineID: engineID) { cover, now in
            if isLoading {
                cover.committed(at: now, reportsPaint: reportsPaint)
            } else {
                cover.loadEnded(at: now)
            }
        }
    }

    /// The Peek's page drew something.
    func peekPagePainted(engineID: UUID) {
        changePeekCover(engineID: engineID) { cover, _ in cover.painted() }
    }

    /// Brings `peekCoverPhase` up to the clock and sets the next wake-up.
    func refreshPeekCover() {
        guard peekSession != nil else { return }
        let now = peekCoverClock()
        peekCover.advance(to: now)
        let phase = peekCover.phase(at: now)
        if phase != peekCoverPhase { peekCoverPhase = phase }
        peekCoverTimer?.cancel()
        peekCoverTimer = nil
        if peekCover.isLifted {
            stopPeekPaintReports()
        } else if let next = peekCover.nextChange(after: now) {
            let timer = DispatchWorkItem { [weak self] in self?.refreshPeekCover() }
            peekCoverTimer = timer
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0, next - now), execute: timer)
        }
    }

    private func changePeekCover(engineID: UUID, _ change: (inout PeekPageCover, TimeInterval) -> Void) {
        guard peekSession?.engineID == engineID else { return }
        change(&peekCover, peekCoverClock())
        refreshPeekCover()
    }

    private func stopPeekPaintReports() {
        guard let reporter = peekEngine as? FirstPaintReporting, reporter.onFirstPaint != nil else { return }
        reporter.onFirstPaint = nil
    }
}
