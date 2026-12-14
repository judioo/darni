import SidebarModel
import SwiftUI

/// A private window's downloads, at the foot of its sidebar (security PD-01,
/// 2026-12-14): a button that shows once the window's session has a
/// download, with the start cue (the file's icon drops into it), the ring
/// while one runs, and the session's own tray. A private window has no
/// Library, so this is the only place its downloads show; no browser window
/// shows them, counts them or saves them.
struct PrivateDownloadsBar: View {
    let downloads: DownloadsController
    let session: UUID
    @State private var showsTray = false
    @State private var catches = 0

    static let height: CGFloat = 38
    static let symbol = "arrow.down.to.line"

    /// The button shows while the session has a row, and while its tray is open.
    static func showsButton(rows: Int, trayOpen: Bool) -> Bool { rows > 0 || trayOpen }

    var body: some View {
        let list = downloads.privateDownloads.list(in: session)
        let summary = list.summary
        let shows = Self.showsButton(rows: summary.rows, trayOpen: showsTray)
        let progress = LibraryButtonProgress(activeCount: summary.active, activeFraction: summary.activeFraction)
        HStack(spacing: 0) {
            LibraryButton(isRevealed: false, symbol: Self.symbol, progress: progress, catches: catches, action: { showsTray.toggle() }, onHover: { _ in })
                .frame(width: LibraryButton.chipSize, height: LibraryButton.chipSize)
                .overlay(alignment: .topTrailing) {
                    if downloads.hasDangerous(inPrivateSession: session) {
                        Circle().fill(Color.orange).frame(width: 6, height: 6).offset(x: -3, y: 3)
                    }
                }
                // The layer is here before the button shows: the first download's icon has somewhere to drop.
                .overlay { DownloadStartCueLayer(cue: downloads.privateDownloads.startCues[session]) { catches += 1 } }
                .darniHelp(summary.active > 0 ? "Downloads — \(summary.active) in progress" : "Downloads in this private window")
                .accessibilityLabel("Downloads")
                .accessibilityValue(progress.accessibilityValue(activeCount: summary.active) ?? "")
                .opacity(shows ? 1 : 0)
                .allowsHitTesting(shows)
                .accessibilityHidden(!shows)
                .popover(isPresented: $showsTray, arrowEdge: .top) {
                    DownloadsTrayView(downloads: downloads, privateSession: session)
                }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .frame(height: shows ? Self.height : 0)
        .animation(.easeOut(duration: 0.15), value: shows)
    }
}
