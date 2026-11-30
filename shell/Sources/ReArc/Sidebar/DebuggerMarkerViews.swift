import SidebarModel
import SwiftUI

/// DB-01's marks: one colour and one symbol wherever a debugged tab shows.
enum DebuggerMarker {
    static let symbol = "dot.radiowaves.left.and.right"
    static let color = Color.orange
    static let edgeWidth: CGFloat = 2
}

/// Over a page that an extension's debugger controls: a thin edge round the
/// card and, under the toolbar, "<Extension> is controlling this tab" with
/// Stop. Every pane of a split counts; Stop ends every session on them. A
/// view of its own, so the sessions it reads redraw this and not the card.
struct DebuggerMarkerLayer: View {
    let model: BrowserViewModel
    /// The tabs this page area shows (a window's selected tab or split panes, or a Little Darni window).
    let tabIDs: [UUID]
    var toolbarHeight: CGFloat = 0
    /// Room left for a notice drawn above it at the same place.
    var topOffset: CGFloat = 0
    var cornerRadius: CGFloat = 8

    private var sessions: [DebuggerSession] { tabIDs.flatMap { model.controllingSessions(onTab: $0) } }

    var body: some View {
        let sessions = sessions
        if let text = DebuggerSessionText.strip(sessions) {
            ZStack(alignment: .top) {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(DebuggerMarker.color, lineWidth: DebuggerMarker.edgeWidth)
                    .allowsHitTesting(false)
                DebuggerStrip(text: text) { tabIDs.forEach { model.stopDebugging(tab: $0) } }
                    .padding(.top, toolbarHeight + 8 + topOffset)
            }
            .transition(.opacity)
        }
    }
}

/// The strip: drawn as a toast is, with the symbol and Stop.
struct DebuggerStrip: View {
    let text: String
    let stop: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: DebuggerMarker.symbol)
                .foregroundStyle(DebuggerMarker.color)
            Text(text)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
                .truncationMode(.tail)
            Button(DebuggerSessionText.stopLabel, action: stop)
                .controlSize(.small)
                .accessibilityHint("Ends the extension's control of this tab")
        }
        .padding(.horizontal, 12)
        .frame(height: ShellToastView.height)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(DebuggerMarker.color.opacity(0.6), lineWidth: 1))
        .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(text)
    }
}
