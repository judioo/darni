import AppKit
import SwiftUI
import SidebarModel
import UniformTypeIdentifiers

/// The slot between the media stack and the bottom bar for Arc's "New Arc
/// Version Available" pill (ARC-RECORDING-2026-11-06.md §2 rule 6;
/// UPDATE-NOTICE.md). Empty while `BrowserViewModel.availableUpdate` is nil.
struct UpdateBannerSlot: View {
    let update: AvailableUpdate?
    let install: () -> Void

    var body: some View {
        if let update {
            UpdateNoticePill(update: update, install: install)
        }
    }
}

/// The Library button's downloads quick view (§5.1): the latest downloads
/// rising out of the button, newest at the bottom, on a panel of Darni's own
/// (`DarniMenuSurface`, with no material: nothing under it shows through).
/// Arc's rows sit straight on its sidebar; over a sidebar full of tabs that
/// drew the names over the tab titles (owner report 2026-12-08). Click a row
/// to open the file, drag it out to drag the file, right-click it for the
/// download's menu.
struct RecentDownloadsStack: View {
    let records: [DownloadRecord]
    let downloads: DownloadsController

    static let iconSize: CGFloat = 40
    /// The panel from the sidebar's edges, and its rows from its own.
    static let panelInset: CGFloat = 6
    static let panelPadding: CGFloat = 4
    /// The panel's bottom edge above the bar.
    static let panelLift: CGFloat = 2
    static let leading: CGFloat = 4
    static let iconSpacing: CGFloat = 12
    static let trailing: CGFloat = 8
    static let shadow = DarniMenuSurface.Shadow(lightOpacity: 0.18, darkOpacity: 0.45, radius: 12, y: 4)

    var body: some View {
        let now = Date()
        VStack(spacing: 0) {
            ForEach(Array(records.enumerated()).reversed(), id: \.element.id) { index, record in
                RecentDownloadRow(record: record, time: RecentDownloads.relativeTime(record.updatedAt, now: now)) {
                    downloads.perform(.open, on: record.id)
                }
                .downloadMenu(for: record, downloads: downloads)
                .modifier(QuickViewRowPose(fromBottom: index))
            }
        }
        .padding(Self.panelPadding)
        .background { QuickViewPanel() }
        .padding(.horizontal, Self.panelInset)
        .padding(.bottom, Self.panelLift)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Recent Downloads")
    }
}

/// The quick view's panel. It takes the clicks between its rows, so none
/// reaches a tab under it, and follows the quick view's clock
/// (`DownloadsQuickView.panel`).
private struct QuickViewPanel: View {
    @Environment(\.quickViewClock) private var clock

    var body: some View {
        let pose = clock.map { DownloadsQuickView.panel($0.phase, elapsed: $0.elapsed) } ?? .rest
        Color.clear
            .darniMenuSurface(shadow: RecentDownloadsStack.shadow, isOpaque: true)
            .contentShape(Rectangle())
            .onTapGesture {}
            .scaleEffect(x: 1, y: pose.scale, anchor: .bottom)
            .opacity(pose.opacity)
            .accessibilityHidden(true)
    }
}

/// Drives the quick view's open and close. The transition animates the
/// phase's elapsed time linearly; each row turns it into its own pose with
/// `DownloadsQuickView.pose`, so the curves and stagger are Arc's measured
/// ones rather than a spring's. Reduce Motion fades only.
enum QuickViewMotion {
    static func transition(reduceMotion: Bool) -> AnyTransition {
        if reduceMotion { return .opacity.animation(.easeOut(duration: 0.15)) }
        return .asymmetric(
            insertion: .modifier(active: QuickViewClockModifier(.opening, elapsed: 0),
                                 identity: QuickViewClockModifier(.opening, elapsed: DownloadsQuickView.openDuration))
                .animation(.linear(duration: DownloadsQuickView.openDuration)),
            removal: .modifier(active: QuickViewClockModifier(.closing, elapsed: DownloadsQuickView.closeDuration),
                               identity: QuickViewClockModifier(.closing, elapsed: 0))
                .animation(.linear(duration: DownloadsQuickView.closeDuration)))
    }

    /// The update pill gives way within a few frames and comes back once the stack has gone.
    static func pill(reduceMotion: Bool, showingDownloads: Bool) -> Animation {
        showingDownloads ? .easeOut(duration: 0.06)
            : .easeIn(duration: 0.15).delay(reduceMotion ? 0 : DownloadsQuickView.closeDuration)
    }
}

private struct QuickViewClock: Equatable {
    var phase: DownloadsQuickView.Phase
    var elapsed: TimeInterval
}

private struct QuickViewClockKey: EnvironmentKey {
    static let defaultValue: QuickViewClock? = nil
}

private extension EnvironmentValues {
    var quickViewClock: QuickViewClock? {
        get { self[QuickViewClockKey.self] }
        set { self[QuickViewClockKey.self] = newValue }
    }
}

private struct QuickViewClockModifier: ViewModifier, Animatable {
    var phase: DownloadsQuickView.Phase
    var animatableData: TimeInterval

    init(_ phase: DownloadsQuickView.Phase, elapsed: TimeInterval) {
        self.phase = phase
        animatableData = elapsed
    }

    func body(content: Content) -> some View {
        content.environment(\.quickViewClock, QuickViewClock(phase: phase, elapsed: animatableData))
    }
}

/// Reads the clock here rather than in the row, so a frame redraws only the offset and opacity.
private struct QuickViewRowPose: ViewModifier {
    let fromBottom: Int
    @Environment(\.quickViewClock) private var clock

    func body(content: Content) -> some View {
        let pose = clock.map { DownloadsQuickView.pose($0.phase, fromBottom: fromBottom, elapsed: $0.elapsed) } ?? .rest
        content
            .offset(y: pose.offset)
            .opacity(pose.opacity)
    }
}

private struct RecentDownloadRow: View {
    let record: DownloadRecord
    let time: String
    let open: () -> Void
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: RecentDownloadsStack.iconSpacing) {
            DownloadFileIcon(fileName: record.fileName, path: record.targetPath, size: RecentDownloadsStack.iconSize, kind: .thumbnail)
            // The panel's own ink, as a Darni menu's rows: the sidebar's is fitted to the space's colour, not to the panel.
            VStack(alignment: .leading, spacing: 0) {
                Text(record.fileName)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Color.primary.opacity(0.85))
                Text(time)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .padding(.leading, RecentDownloadsStack.leading)
        .padding(.trailing, RecentDownloadsStack.trailing)
        .frame(height: CGFloat(DownloadsQuickView.rowPitch))
        .background(isHovering ? Color.primary.opacity(0.08) : .clear,
                    in: RoundedRectangle(cornerRadius: DarniMenuMetrics.rowRadius, style: .continuous))
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .onTapGesture(perform: open)
        .onDrag { DownloadDrag.provider(for: record.targetPath) }
        // The file's and its folder's names: the path would show the person's folders.
        .darniHelp(DownloadLocationText.tooltip(fileName: record.fileName, targetPath: record.targetPath))
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("\(record.fileName), \(time)")
    }
}

/// Arc's Library button: a 30 pt chip under the pointer, at once and gone as
/// soon as it leaves (the stack lingers on its own timer), and the box pops
/// as the quick view opens. It is also where a download shows: a file icon
/// drops into it as one starts (`DownloadStartCueLayer`), and a ring runs
/// round its chip while any is running.
struct LibraryButton: View {
    let isRevealed: Bool
    /// Arc's box; a private window's sidebar has no Library, and its button is for downloads alone.
    var symbol = "archivebox.fill"
    /// The downloads that are running, drawn round the chip.
    var progress: LibraryButtonProgress = .none
    /// Start cues that have reached the box: it pops as it takes each.
    var catches = 0
    let action: () -> Void
    let onHover: (Bool) -> Void
    @State private var isHovering = false
    /// Bumped on each reveal only, so the box pops on open and not on close.
    @State private var reveals = 0
    @Environment(\.themeChrome) private var chrome
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let chipSize: CGFloat = 30
    static let chipRadius: CGFloat = 7

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14))
                .foregroundStyle(chrome.glyph)
                .symbolEffect(.bounce.up, options: .speed(1.4), value: reveals)
                .frame(width: 18, height: 24)
                .background {
                    ZStack {
                        RoundedRectangle(cornerRadius: Self.chipRadius, style: .continuous)
                            .fill(chrome.isDark ? Color.white.opacity(0.1) : Color.black.opacity(0.08))
                            .opacity(isHovering ? 1 : 0)
                        if progress != .none {
                            LibraryProgressRing(progress: progress, track: chrome.glyph.opacity(0.2), ink: chrome.accent)
                                .transition(.opacity)
                        }
                    }
                    .frame(width: Self.chipSize, height: Self.chipSize)
                    .animation(.easeOut(duration: 0.2), value: progress == .none)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.065)) { isHovering = hovering }
            onHover(hovering)
        }
        .onChange(of: isRevealed) { _, revealed in
            if revealed, !reduceMotion { reveals += 1 }
        }
        .onChange(of: catches) { _, _ in
            if !reduceMotion { reveals += 1 }
        }
    }
}

/// The bars' Library button with what the downloads show on it: the ring
/// while any runs and the start cue. It reads the downloads here, so a
/// transfer's progress redraws this button and not the bar around it.
struct DownloadsLibraryButton: View {
    let downloads: DownloadsController
    var isRevealed = false
    let action: () -> Void
    var onHover: (Bool) -> Void = { _ in }
    @State private var catches = 0

    var body: some View {
        let progress = LibraryButtonProgress(activeCount: downloads.activeCount, activeFraction: downloads.activeFraction)
        LibraryButton(isRevealed: isRevealed, progress: progress, catches: catches, action: action, onHover: onHover)
            .overlay { DownloadStartCueLayer(cue: downloads.startCue) { catches += 1 } }
            .accessibilityValue(progress.accessibilityValue(activeCount: downloads.activeCount) ?? "")
    }
}

/// The Library button's chip outline from its top centre, clockwise: the
/// path the progress ring is cut from, so progress starts at 12 o'clock.
struct LibraryChipOutline: Shape {
    var radius: CGFloat = LibraryButton.chipRadius
    /// Half the ring's line, so the stroke stays inside the chip.
    var inset: CGFloat = LibraryProgressRing.lineWidth / 2

    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: inset, dy: inset)
        let c = min(max(radius - inset, 0), min(r.width, r.height) / 2)
        var path = Path()
        path.move(to: CGPoint(x: r.midX, y: r.minY))
        path.addLine(to: CGPoint(x: r.maxX - c, y: r.minY))
        path.addArc(center: CGPoint(x: r.maxX - c, y: r.minY + c), radius: c, startAngle: .degrees(-90), endAngle: .degrees(0), clockwise: false)
        path.addLine(to: CGPoint(x: r.maxX, y: r.maxY - c))
        path.addArc(center: CGPoint(x: r.maxX - c, y: r.maxY - c), radius: c, startAngle: .degrees(0), endAngle: .degrees(90), clockwise: false)
        path.addLine(to: CGPoint(x: r.minX + c, y: r.maxY))
        path.addArc(center: CGPoint(x: r.minX + c, y: r.maxY - c), radius: c, startAngle: .degrees(90), endAngle: .degrees(180), clockwise: false)
        path.addLine(to: CGPoint(x: r.minX, y: r.minY + c))
        path.addArc(center: CGPoint(x: r.minX + c, y: r.minY + c), radius: c, startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false)
        path.closeSubpath()
        return path
    }
}

/// A piece of the chip's outline: `length` of it from `start`, both as
/// fractions of the way round; it runs on past the top when it must.
struct LibraryChipArc: Shape {
    var start: Double
    var length: Double

    var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(start, length) }
        set { start = newValue.first; length = newValue.second }
    }

    /// The pieces of 0…1 the arc covers: one, or two when it passes the top.
    static func segments(start: Double, length: Double) -> [ClosedRange<Double>] {
        let length = min(max(length, 0), 1)
        guard length > 0 else { return [] }
        guard length < 1 else { return [0 ... 1] }
        let from = start - start.rounded(.down)
        let to = from + length
        return to <= 1 ? [from ... to] : [from ... 1, 0 ... (to - 1)]
    }

    func path(in rect: CGRect) -> Path {
        let outline = LibraryChipOutline().path(in: rect)
        var path = Path()
        for segment in Self.segments(start: start, length: length) {
            path.addPath(outline.trimmedPath(from: segment.lowerBound, to: segment.upperBound))
        }
        return path
    }
}

/// The ring round the Library button's chip while downloads run: as much of
/// it as has arrived, or a piece going round when the size is not known
/// (still, and whole, under Reduce Motion).
struct LibraryProgressRing: View {
    let progress: LibraryButtonProgress
    let track: Color
    let ink: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let lineWidth: CGFloat = 2
    /// How much of the outline the moving piece is, and how long a turn takes.
    static let movingLength = 0.25
    static let turn: TimeInterval = 1.1

    private var style: StrokeStyle { StrokeStyle(lineWidth: Self.lineWidth, lineCap: .round) }

    var body: some View {
        ZStack {
            LibraryChipOutline().stroke(track, lineWidth: Self.lineWidth)
            switch progress {
            case .none:
                EmptyView()
            case .fraction(let fraction):
                LibraryChipArc(start: 0, length: fraction)
                    .stroke(ink, style: style)
                    .animation(.easeOut(duration: 0.25), value: fraction)
            case .indeterminate:
                if reduceMotion {
                    LibraryChipOutline().stroke(ink.opacity(0.6), lineWidth: Self.lineWidth)
                } else {
                    TimelineView(.animation) { timeline in
                        let turns = timeline.date.timeIntervalSinceReferenceDate / Self.turn
                        LibraryChipArc(start: turns - turns.rounded(.down), length: Self.movingLength).stroke(ink, style: style)
                    }
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The start cue over the Library button: the new download's file icon
/// drops into the box (`DownloadStartCueMotion`). It is drawn over the
/// button and takes no pointer. `landed` runs as each icon reaches the box.
/// `cue` is the newest start its window may show: the shared list's in a
/// browser window, its own session's in a private window (PD-01).
struct DownloadStartCueLayer: View {
    let cue: DownloadStartCue?
    var landed: () -> Void = {}
    @State private var flying: DownloadStartCue?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if let cue = flying {
                DownloadStartCueIcon(fileName: cue.fileName, reduceMotion: reduceMotion)
                    .id(cue.serial)
            }
        }
        .frame(width: 0, height: 0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: cue) { _, cue in
            guard let cue else { return }
            flying = cue
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(DownloadStartCueMotion.duration(reduceMotion: reduceMotion) * 1_000_000_000))
                // A newer cue is on its way down: it clears itself.
                guard flying?.serial == cue.serial else { return }
                flying = nil
                landed()
            }
        }
    }
}

/// One cue's icon: its type's icon, which needs no read of the file.
private struct DownloadStartCueIcon: View {
    let fileName: String
    let reduceMotion: Bool
    @State private var elapsed: TimeInterval = 0

    var body: some View {
        DownloadFileIcon(fileName: fileName, path: "", size: CGFloat(DownloadStartCueMotion.iconSize))
            .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
            .modifier(DownloadStartCuePose(elapsed: elapsed, reduceMotion: reduceMotion))
            .onAppear {
                let duration = DownloadStartCueMotion.duration(reduceMotion: reduceMotion)
                withAnimation(.linear(duration: duration)) { elapsed = duration }
            }
    }
}

/// Animates the cue's clock linearly; the pose at each moment is the model's.
struct DownloadStartCuePose: ViewModifier, Animatable {
    var elapsed: TimeInterval
    let reduceMotion: Bool

    var animatableData: TimeInterval {
        get { elapsed }
        set { elapsed = newValue }
    }

    func body(content: Content) -> some View {
        let pose = DownloadStartCueMotion.pose(elapsed: elapsed, reduceMotion: reduceMotion)
        content
            .scaleEffect(pose.scale)
            .offset(y: pose.offset)
            .opacity(pose.opacity)
    }
}
