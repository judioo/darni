import AppKit
import SwiftUI
import SidebarModel

/// The sidebar's live video card (MINI-PLAYER.md §5.2, a ReArc addition):
/// the tab's PiP video at the sidebar's width above its strip row, one 8 pt
/// card. Hover shows the controls; a click on the video goes to the tab.
struct LivePlayerCard: View {
    let model: BrowserViewModel
    let info: MediaStripInfo

    var body: some View {
        let video = model.liveVideo(for: info.id)
        let height = LiveVideoLayout.videoHeight(
            sidebarWidth: Double(model.sidebarWidth),
            naturalSize: video?.naturalSize.map { (Double($0.width), Double($0.height)) }
        )
        VStack(spacing: 0) {
            ZStack {
                Color.black
                if let video {
                    // Shown at once, over the card's black. The engine's first-frame event is its first
                    // layer update, which can come up to 10 s after the picture (viz sends unchanged
                    // layer parameters again only that often): a card that waits for it is black until then.
                    LiveVideoHostView(video: video, owner: .sidebar)
                    if model.blankLiveVideos.contains(info.id) {
                        LiveVideoStill(model: model, tabID: info.id)
                    }
                    LiveVideoControls(model: model, tabID: info.id, video: video, style: .sidebar)
                }
            }
            .frame(height: CGFloat(height))
            .clipped()
            // Darni's own line, outside the picture: where the video comes from.
            VideoSourceLine(label: model.videoSourceLabel(for: info.id), onDark: false)
                .frame(height: 18)
            MediaStripRow(model: model, info: info)
        }
        .clipShape(RoundedRectangle(cornerRadius: MediaStripMetrics.radius, style: .continuous))
        .background(MediaStripBackground())
        .animation(.spring(response: 0.3, dampingFraction: 0.9), value: height)
        .task(id: video?.overlayID) { await model.watchLiveVideo(info.id) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Video from \(info.title)")
        // The strip's menu, over the whole card: a right-click on the picture opens it too.
        .darniMenu(MediaStripMenu.label(for: info)) { MediaStripMenu.items(for: info, model: model) }
    }
}

/// What a live video shows when its view has no picture (`watchLiveVideo`):
/// the tab's snapshot, else its icon and title, and where the video plays.
/// Never a black box; the controls stay over it and a click goes to the tab.
struct LiveVideoStill: View {
    let model: BrowserViewModel
    let tabID: Tab.ID

    var body: some View {
        let tab = model.store.tab(withID: tabID)
        ZStack {
            Color.black
            if let still = model.liveVideoStills[tabID] {
                Image(nsImage: still)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .opacity(0.7)
            } else if let tab {
                SiteIconView(image: model.favicon(for: tab), token: tab.faviconToken, size: 28)
            }
            VStack {
                Spacer(minLength: 0)
                Text("The video plays in its tab")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.bottom, 22)
            }
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityElement()
        .accessibilityLabel("No picture from \(tab?.displayTitle ?? "the video"); it plays in its tab")
    }
}

/// Hover controls over a live video: scrims, play/pause in the centre (with
/// previous and next when the video offers them), back to tab and the title
/// top left, pop out (or dock), hide video and close top right, and a
/// scrubber along the bottom (§5.3). A click elsewhere on the video goes to the tab.
struct LiveVideoControls: View {
    enum Style { case sidebar, panel }

    let model: BrowserViewModel
    let tabID: Tab.ID
    let video: any LiveVideoHandle
    let style: Style
    @State private var isHovering = false
    @State private var isScrubbing = false

    var body: some View {
        ZStack {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { model.goToMediaTab(tabID) }
            if isHovering || isScrubbing {
                controls.transition(.opacity)
            }
        }
        .onHover { hovering in
            withAnimation(.easeOut(duration: hovering ? 0.15 : 0.25)) { isHovering = hovering }
        }
    }

    private var controls: some View {
        ZStack {
            VStack(spacing: 0) {
                LinearGradient(colors: [.black.opacity(0.35), .clear], startPoint: .top, endPoint: .bottom).frame(height: 28)
                Spacer(minLength: 0)
                LinearGradient(colors: [.clear, .black.opacity(0.45)], startPoint: .top, endPoint: .bottom).frame(height: 40)
            }
            .allowsHitTesting(false)
            VStack(spacing: 0) {
                HStack(spacing: 4) {
                    overlayButton("arrow.up.backward.square", help: "Back to Tab") { model.goToMediaTab(tabID) }
                    Text(model.store.tab(withID: tabID)?.displayTitle ?? "")
                        .font(.system(size: 11)).foregroundStyle(.white).lineLimit(1)
                        .allowsHitTesting(false)
                    Spacer(minLength: 0)
                    ForEach(Self.moves(for: style), id: \.self) { place in
                        overlayButton(Self.symbol(for: place), help: Self.help(for: place)) { model.moveVideo(tabID, to: place) }
                    }
                    overlayButton("xmark", help: "Close Player") { model.closeLiveVideo(tabID) }
                }
                .padding(.horizontal, 4)
                Spacer(minLength: 0)
                LiveVideoScrubber(video: video, isScrubbing: $isScrubbing)
                    .padding(.horizontal, 8)
                    .padding(.bottom, 6)
            }
            // Track buttons only when offered: the floating panel has no strip row to dim them in.
            HStack(spacing: 16) {
                if video.canSkipTracks.previous {
                    centreButton("backward.end.fill", size: 18, help: "Previous") { model.mediaPreviousTrack(tabID) }
                }
                centreButton(video.isPlaying ? "pause.fill" : "play.fill", size: 28, help: video.isPlaying ? "Pause" : "Play") {
                    video.perform(.togglePlayPause)
                }
                if video.canSkipTracks.next {
                    centreButton("forward.end.fill", size: 18, help: "Next") { model.mediaNextTrack(tabID) }
                }
            }
        }
    }

    /// The other places the top right offers, whatever the setting (it
    /// decides only where a video starts): the panel docks into the sidebar,
    /// the sidebar card pops out, and both hide the video into its strip with
    /// a window's "–" just left of ×.
    static func moves(for style: Style) -> [VideoLeaveMode] {
        switch style {
        case .sidebar: [.pictureInPicture, .controlsOnly]
        case .panel: [.sidebar, .controlsOnly]
        }
    }

    static func symbol(for place: VideoLeaveMode) -> String {
        switch place {
        case .pictureInPicture: "pip.exit"
        case .sidebar: "sidebar.left"
        case .controlsOnly: "minus"
        }
    }

    static func help(for place: VideoLeaveMode) -> String {
        place == .pictureInPicture ? "Open Picture in Picture" : place.moveTitle
    }

    private func centreButton(_ systemName: String, size: CGFloat, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: size)).foregroundStyle(.white)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .darniHelp(help)
        .accessibilityLabel(help)
    }

    private func overlayButton(_ systemName: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 13)).foregroundStyle(.white)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .darniHelp(help)
        .accessibilityLabel(help)
    }
}

/// A 3 pt track (5 pt on hover) from the engine's media position; drag seeks.
/// Hidden without a finite duration (live streams).
struct LiveVideoScrubber: View {
    let video: any LiveVideoHandle
    @Binding var isScrubbing: Bool
    @State private var isHovering = false
    @State private var dragFraction: Double?

    var body: some View {
        if let duration = video.duration, duration > 0 {
            TimelineView(.periodic(from: .now, by: 0.25)) { context in
                let fraction = dragFraction ?? min(1, max(0, (video.position(at: context.date) ?? 0) / duration))
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.35))
                        Capsule().fill(.white).frame(width: geometry.size.width * fraction)
                    }
                    .frame(height: isHovering || isScrubbing ? 5 : 3)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            isScrubbing = true
                            dragFraction = min(1, max(0, value.location.x / max(1, geometry.size.width)))
                        }
                        .onEnded { _ in
                            if let dragFraction { video.seek(to: dragFraction * duration) }
                            dragFraction = nil
                            isScrubbing = false
                        })
                }
            }
            .frame(height: 12)
            .onHover { isHovering = $0 }
        }
    }
}

/// Parents the engine's video view. The same view moves between the sidebar
/// card and the floating panel. The panel outranks a sidebar (it is only on
/// screen while the placement is `.panel`), and a key window's sidebar
/// outranks another window's. When a host lets the view go, the next host
/// waiting for it adopts it, so the order in which SwiftUI and the panel
/// update doesn't matter. Each layout reports the view's screen rect to the engine.
struct LiveVideoHostView: NSViewRepresentable {
    enum Owner { case sidebar, panel }

    let video: any LiveVideoHandle
    let owner: Owner

    func makeNSView(context: Context) -> LiveVideoContainerView {
        LiveVideoContainerView(owner: owner)
    }

    func updateNSView(_ container: LiveVideoContainerView, context: Context) {
        container.host(video)
    }

    static func dismantleNSView(_ container: LiveVideoContainerView, coordinator: ()) {
        container.release()
    }
}

final class LiveVideoContainerView: NSView {
    /// Every host in a window, so a released view can go to the next one.
    private static let hosts = NSHashTable<LiveVideoContainerView>.weakObjects()

    let owner: LiveVideoHostView.Owner
    private var video: (any LiveVideoHandle)?

    init(owner: LiveVideoHostView.Owner) {
        self.owner = owner
        super.init(frame: .zero)
        // The engine's picture is cut to this view, whatever the engine does with its layers: a
        // page's video never covers Darni's controls, the address field or anything outside its
        // card (security PRE-video-leave-modes-tab-118.md §3). tab/118 changes where that layer sits.
        wantsLayer = true
        clipsToBounds = true
        layer?.masksToBounds = true
    }

    /// AppKit makes a layer anew when the view moves between windows: it is cut again.
    override func makeBackingLayer() -> CALayer {
        let layer = super.makeBackingLayer()
        layer.masksToBounds = true
        return layer
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }

    func host(_ video: any LiveVideoHandle) {
        self.video = video
        adoptIfPossible()
    }

    func release() {
        let view = video?.view
        video = nil
        Self.hosts.remove(self)
        guard let view, view.superview === self else { return }
        view.removeFromSuperview()
        for other in Self.hosts.allObjects where other.video?.view === view {
            other.adoptIfPossible()
            if view.superview != nil { break }
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            release()
        } else {
            adoptIfPossible()
        }
    }

    override func layout() {
        super.layout()
        guard let view = video?.view, view.superview === self else { return }
        view.frame = bounds
        reportFrame()
    }

    /// Whether this host keeps the view rather than give it to `other`.
    private func outranks(_ other: LiveVideoContainerView) -> Bool {
        guard let window, window !== other.window else { return false }
        switch (owner, other.owner) {
        case (.panel, .sidebar): return true
        case (.sidebar, .panel): return false
        default: return window.isVisible && window.isKeyWindow
        }
    }

    private func adoptIfPossible() {
        guard let video, window != nil else { return }
        Self.hosts.add(self)
        let view = video.view
        if view.superview !== self {
            if let holder = view.superview as? LiveVideoContainerView, holder.outranks(self) { return }
            view.removeFromSuperview()
            view.frame = bounds
            view.autoresizingMask = [.width, .height]
            addSubview(view)
        }
        needsLayout = true
        reportFrame()
    }

    private func reportFrame() {
        guard let window, let video, video.view.superview === self, let primary = NSScreen.screens.first else { return }
        let onScreen = window.convertToScreen(convert(bounds, to: nil))
        video.reportScreenFrame(CGRect(x: onScreen.minX, y: primary.frame.maxY - onScreen.maxY,
                                       width: onScreen.width, height: onScreen.height))
    }
}
