import AppKit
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
                DebuggerStrip(text: text, details: DebuggerSessionText.details(sessions),
                              icon: sessions.first.flatMap { model.extensions.iconPNG(of: $0.extensionID) }.flatMap(NSImage.init(data:)),
                              turnOff: tabIDs.flatMap { model.debuggerSessions.reattachedAfterStop(onTab: $0) }
                                .map { session in (DebuggerSessionText.turnOffLabel(session), { model.turnOffDebuggingExtension(session) }) },
                              stop: { tabIDs.forEach { model.stopDebugging(tab: $0) } })
                    .padding(.top, toolbarHeight + 8 + topOffset)
            }
            .transition(.opacity)
        }
    }
}

/// Sessions on targets with no tab (another extension's worker, a browser-wide
/// target): said in every browser window, as the windows-behind notice is,
/// until they end. Stop ends them.
struct DebuggerAppNoticeLayer: View {
    let model: BrowserViewModel
    var toolbarHeight: CGFloat = 0
    var topOffset: CGFloat = 0

    var body: some View {
        let sessions = model.debuggerSessions.withoutTab
        if let text = DebuggerSessionText.appNotice(sessions) {
            DebuggerStrip(text: text, details: DebuggerSessionText.details(sessions),
                          icon: sessions.first.flatMap { model.extensions.iconPNG(of: $0.extensionID) }.flatMap(NSImage.init(data:)),
                          turnOff: model.debuggerSessions.reattachedAfterStop(onTab: nil)
                            .map { session in (DebuggerSessionText.turnOffLabel(session), { model.turnOffDebuggingExtension(session) }) },
                          stop: { model.stopDebuggingWithoutTab() })
                .padding(.top, toolbarHeight + 8 + topOffset)
        }
    }
}

/// Where the strip's parts go. The row with Stop is the strip: its size and
/// its place never depend on whether Turn Off is offered. Turn Off has a row
/// of its own under it, from the strip's leading edge, in a place where no
/// control was.
///
/// Until 1741 Turn Off was added inside the strip, after Stop. The strip is
/// centred, so it grew to both sides and Stop moved left: "Turn Off
/// <Extension>" came to where Stop had just been, and a second click there
/// (the extension attaches again at once after a Stop) switched the
/// extension off.
enum DebuggerStripMetrics {
    /// Between the strip and the Turn Off row under it.
    static let rowSpacing: CGFloat = 6
    static let turnOffRowHeight: CGFloat = 26
    /// What a notice drawn under a strip leaves between them.
    static let gapBelow: CGFloat = 6

    /// The strip's height: one row, and the Turn Off row under it while it is offered.
    static func height(offersTurnOff: Bool) -> CGFloat {
        ShellToastView.height + (offersTurnOff ? rowSpacing + turnOffRowHeight : 0)
    }

    /// The room a strip takes above a notice drawn under it.
    static func room(offersTurnOff: Bool) -> CGFloat { height(offersTurnOff: offersTurnOff) + gapBelow }
}

private extension View {
    /// The strip's capsule: drawn as a toast is, with DB-01's edge colour. The strip's row and its Turn Off row both.
    func debuggerCapsule() -> some View {
        background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(DebuggerMarker.color.opacity(0.6), lineWidth: 1))
            .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
    }
}

/// The strip: drawn as a toast is, with the extension's icon (its name is its
/// own claim; the icon and, in the tooltip, its ID make it checkable) and
/// Stop. Turn Off, for an extension that attached again after a Stop, is in a
/// row of its own under the strip (`DebuggerStripMetrics`).
struct DebuggerStrip: View {
    let text: String
    var details: String = ""
    var icon: NSImage? = nil
    var turnOff: [(String, () -> Void)] = []
    let stop: () -> Void

    var body: some View {
        row
            // Room below only: the row keeps its width, its height and its top edge.
            .padding(.bottom, DebuggerStripMetrics.height(offersTurnOff: !turnOff.isEmpty) - ShellToastView.height)
            .overlay(alignment: .bottomLeading) {
                if !turnOff.isEmpty { turnOffRow }
            }
            // Stop and Turn Off stay buttons of their own, in this order, for VoiceOver and for the layout's test.
            .accessibilityElement(children: .contain)
            .accessibilityLabel(text)
    }

    private var row: some View {
        HStack(spacing: 8) {
            Image(systemName: DebuggerMarker.symbol)
                .foregroundStyle(DebuggerMarker.color)
            if let icon {
                Image(nsImage: icon).resizable().interpolation(.high).frame(width: 16, height: 16)
            }
            Text(text)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
                .truncationMode(.tail)
                .darniHelp(details)
            Button(DebuggerSessionText.stopLabel, action: stop)
                .controlSize(.small)
                .accessibilityHint("Ends the extension's control of this tab")
        }
        .padding(.horizontal, 12)
        .frame(height: ShellToastView.height)
        .debuggerCapsule()
    }

    /// Its own size whatever the strip's is: a long name runs on past the strip's trailing edge, under it.
    private var turnOffRow: some View {
        HStack(spacing: 6) {
            ForEach(Array(turnOff.enumerated()), id: \.offset) { _, item in
                Button(item.0, action: item.1)
                    .controlSize(.small)
                    .accessibilityHint("Turns the extension off, so it cannot attach again")
            }
        }
        .padding(.horizontal, 10)
        .frame(height: DebuggerStripMetrics.turnOffRowHeight)
        .debuggerCapsule()
        .fixedSize()
    }
}
