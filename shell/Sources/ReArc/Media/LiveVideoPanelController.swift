import AppKit
import SwiftUI
import SidebarModel

/// The floating Picture in Picture panel for a live video (Arc's PiP window):
/// a borderless, non-activating panel above other windows that parents the
/// same engine view the sidebar card shows. It follows the model: shown
/// while a tab's effective placement is `.panel`, ordered out otherwise
/// (minimized into the strip, docked, or the session ended).
/// `BrowserViewModel.livePanelTabID` says whose video it has on a screen:
/// the strip of that tab hides only then.
@MainActor
final class LiveVideoPanelController {
    private weak var model: BrowserViewModel?
    private var panel: NSPanel?
    /// Keeps the picture's shape while the panel is resized: the source line under it has a fixed height.
    private let sizer = LiveVideoPanelSizer()
    /// Whose video the panel holds: a sidebar tab's, or a private window's tab's.
    private(set) var target: BrowserViewModel.LivePanelTarget?
    var tabID: Tab.ID? {
        if case .tab(let id)? = target { return id }
        return nil
    }
    /// The last frame, so the panel reopens where it was (Arc `lastVideoPIPPosition`).
    private var lastFrame: NSRect?

    init(model: BrowserViewModel) {
        self.model = model
    }

    var isShowing: Bool { panel?.isVisible == true }
    var window: NSWindow? { panel }

    /// Re-evaluates now and whenever what it read changes.
    func track() {
        withObservationTracking { apply() } onChange: { [weak self] in
            DispatchQueue.main.async { self?.track() }
        }
    }

    private func apply() {
        guard let model else { return }
        switch model.resolveLivePanelTarget() {
        case .tab(let id)?:
            guard let video = model.liveVideo(for: id) else { return hide() }
            show(.tab(id), video: video, model: model) {
                AnyView(LiveVideoPanelContent(model: model, tabID: id, video: video, onDrag: $0))
            }
        case .privateTab(let windowID, let tabID)?:
            guard let found = model.privateLiveVideo, found.window.id == windowID, found.tab.id == tabID else { return hide() }
            show(.privateTab(window: windowID, tab: tabID), video: found.video, model: model) {
                AnyView(PrivateLiveVideoPanelContent(model: model, window: found.window, tab: found.tab, video: found.video, onDrag: $0))
            }
        case nil:
            hide()
        }
    }

    private func show(_ target: BrowserViewModel.LivePanelTarget, video: any LiveVideoHandle, model: BrowserViewModel,
                      content: (@escaping (Bool) -> Void) -> AnyView) {
        let panel = self.panel ?? Self.makePanel()
        self.panel = panel
        panel.delegate = sizer
        if self.target != target || panel.contentView == nil {
            self.target = target
            let hosting = NSHostingView(rootView: content { [weak self] ended in self?.drag(ended: ended) })
            hosting.frame = NSRect(origin: .zero, size: panel.frame.size)
            hosting.autoresizingMask = [.width, .height]
            hosting.wantsLayer = true
            hosting.layer?.cornerRadius = 10
            hosting.layer?.masksToBounds = true
            panel.contentView = hosting
        }
        if let size = video.naturalSize, size.width > 0, size.height > 0 {
            sizer.aspect = size.width / size.height
            // The video's shape changed (or is known now): the picture keeps the panel's width.
            let fitted = LiveVideoPanelLayout.size(width: panel.frame.width, aspect: sizer.aspect)
            if panel.isVisible, abs(fitted.height - panel.frame.height) > 0.5 {
                panel.setFrame(NSRect(x: panel.frame.minX, y: panel.frame.maxY - fitted.height, width: fitted.width, height: fitted.height), display: true)
            }
        }
        if !panel.isVisible {
            // On the display the person is looking at: the last frame's place
            // there, or the corner; a panel on another display is out of sight.
            let screens = NSScreen.screens.map(\.visibleFrame)
            let screen = anchorScreen()?.visibleFrame ?? screens.first ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            panel.setFrame(Self.frame(last: lastFrame, naturalSize: video.naturalSize, screens: screens, on: screen), display: false)
            // In front without activating Darni or taking the keyboard (`LiveVideoPanel`).
            panel.orderFrontRegardless()
        }
        let shown = panel.isVisible && Self.isOnScreen(panel.frame) ? tabID : nil
        if model.livePanelTabID != shown { model.livePanelTabID = shown }
    }

    private func hide() {
        if model?.livePanelTabID != nil { model?.livePanelTabID = nil }
        target = nil
        guard let panel, panel.isVisible || panel.contentView != nil else { return }
        lastFrame = panel.frame
        panel.orderOut(nil)
        // Dropping the hosting view takes the video view out of this window.
        panel.contentView = nil
    }

    /// Most of the panel lies on some display.
    private static func isOnScreen(_ frame: NSRect) -> Bool {
        NSScreen.screens.contains { $0.frame.intersection(frame).area >= frame.area / 2 }
    }

    private var dragAnchor: NSPoint?

    /// Moves the panel with the pointer in screen coordinates (the view's own
    /// coordinates move with the panel).
    private func drag(ended: Bool) {
        guard let panel else { return }
        let mouse = NSEvent.mouseLocation
        if let anchor = dragAnchor {
            panel.setFrameOrigin(NSPoint(x: panel.frame.minX + mouse.x - anchor.x, y: panel.frame.minY + mouse.y - anchor.y))
            lastFrame = panel.frame
        }
        dragAnchor = ended ? nil : mouse
    }

    /// The panel, not yet on screen. It never becomes key or main, so showing
    /// it neither activates Darni nor takes the keyboard from the page or the
    /// app the person is in; its buttons answer the pointer all the same.
    static func makePanel() -> NSPanel {
        let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let panel = LiveVideoPanel(contentRect: Self.frame(last: nil, naturalSize: nil, screens: [visible], on: visible),
                                   styleMask: [.borderless, .nonactivatingPanel, .resizable], backing: .buffered, defer: true)
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.minSize = LiveVideoPanelLayout.size(width: LiveVideoPanelLayout.minimumWidth, aspect: 16.0 / 9.0)
        panel.title = "Picture in Picture"
        return panel
    }

    /// The screen of the browser window the person is in (the strip's button,
    /// the switch away that started automatic PiP), else the main screen.
    private func anchorScreen() -> NSScreen? {
        let window = [NSApp.keyWindow, NSApp.mainWindow].compactMap { $0 }.first { $0 !== panel && !($0 is NSPanel) }
            ?? NSApp.orderedWindows.first { $0 !== panel && !($0 is NSPanel) && $0.isVisible }
        return window?.screen ?? NSScreen.main ?? NSScreen.screens.first
    }

    /// Where the panel opens on `target` (a screen's visible frame): the
    /// last frame when it is there; a last frame from another display at the
    /// same place relative to `target`, kept inside it; otherwise 320 pt wide
    /// at the video's aspect, 16 pt in from the bottom right.
    nonisolated static func frame(last: NSRect?, naturalSize natural: CGSize?, screens: [NSRect], on target: NSRect) -> NSRect {
        if let last {
            if target.intersection(last).area >= last.area / 2 { return last }
            if let source = screens.max(by: { $0.intersection(last).area < $1.intersection(last).area }),
               source.intersection(last).area > 0 {
                let size = NSSize(width: min(last.width, target.width), height: min(last.height, target.height))
                let x = target.minX + (last.minX - source.minX) / max(1, source.width - last.width) * (target.width - size.width)
                let y = target.minY + (last.minY - source.minY) / max(1, source.height - last.height) * (target.height - size.height)
                return NSRect(x: min(max(x, target.minX), target.maxX - size.width).rounded(),
                              y: min(max(y, target.minY), target.maxY - size.height).rounded(),
                              width: size.width, height: size.height)
            }
        }
        var aspect = 16.0 / 9.0
        if let natural, natural.width > 0, natural.height > 0 { aspect = natural.width / natural.height }
        let size = LiveVideoPanelLayout.size(width: 320, aspect: aspect)
        return NSRect(x: target.maxX - size.width - 16, y: target.minY + 16, width: size.width, height: size.height)
    }
}

/// The floating panel's shape: the picture at the video's aspect, and under
/// it Darni's own line saying where the video comes from (`VideoSourceLabel`).
/// The line is outside the picture: nothing the page draws reaches it.
enum LiveVideoPanelLayout {
    static let sourceLineHeight: CGFloat = 22
    static let minimumWidth: CGFloat = 200

    static func size(width: CGFloat, aspect: CGFloat) -> NSSize {
        let width = max(minimumWidth, width.rounded())
        return NSSize(width: width, height: (width / max(0.1, aspect)).rounded() + sourceLineHeight)
    }
}

/// The panel itself: never key, never main.
final class LiveVideoPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Resizing keeps the picture's aspect over the fixed source line.
final class LiveVideoPanelSizer: NSObject, NSWindowDelegate {
    var aspect: CGFloat = 16.0 / 9.0

    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        LiveVideoPanelLayout.size(width: frameSize.width, aspect: aspect)
    }
}

/// Darni's line under (or beside) a video that plays outside its page: the
/// page's host, with the session it belongs to when that is a private window
/// or a container. It is one line of Darni's own, never the page's.
struct VideoSourceLine: View {
    let label: VideoSourceLabel
    var onDark = true

    var body: some View {
        HStack(spacing: 4) {
            switch label.context {
            case .privateWindow?: Image(systemName: "eyes").font(.system(size: 9, weight: .semibold))
            case .container?: Image(systemName: "shippingbox.fill").font(.system(size: 9, weight: .semibold))
            case nil: Image(systemName: "globe").font(.system(size: 9, weight: .semibold))
            }
            Text(label.text)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
                .truncationMode(.head)
            Spacer(minLength: 0)
        }
        .foregroundStyle(onDark ? Color.white.opacity(0.85) : Color.primary.opacity(0.7))
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Video from \(label.text)")
        .accessibilityIdentifier("liveVideoSource")
    }
}

/// The panel's content: the video and its hover controls. Dragging the
/// video moves the panel; a click goes to the tab.
struct LiveVideoPanelContent: View {
    let model: BrowserViewModel
    let tabID: Tab.ID
    let video: any LiveVideoHandle
    /// Called while dragging (false) and once at the end (true).
    let onDrag: (Bool) -> Void

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Color.black
                LiveVideoHostView(video: video, owner: .panel)
                if model.blankLiveVideos.contains(tabID) {
                    LiveVideoStill(model: model, tabID: tabID)
                }
                LiveVideoControls(model: model, tabID: tabID, video: video, style: .panel)
                    .panelDrag(onDrag)
            }
            .clipped()
            LiveVideoPanelSourceLine(label: model.videoSourceLabel(for: tabID))
        }
        .ignoresSafeArea()
        .task(id: video.overlayID) { await model.watchLiveVideo(tabID) }
    }
}

/// The panel for a private tab's video: the picture, its own few controls
/// (back to its window's tab, play or pause, close), and the source line
/// marked Private. It has no strip, no sidebar card and no minimize: a
/// private tab's video is here or in its page.
struct PrivateLiveVideoPanelContent: View {
    let model: BrowserViewModel
    let window: PrivateWindowModel
    let tab: PrivateTab
    let video: any LiveVideoHandle
    let onDrag: (Bool) -> Void
    @State private var isHovering = false

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Color.black
                LiveVideoHostView(video: video, owner: .panel)
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { backToTab() }
                    .panelDrag(onDrag)
                if isHovering {
                    HStack(spacing: 16) {
                        button("arrow.up.backward.square", help: "Back to Tab", action: backToTab)
                        button(video.isPlaying ? "pause.fill" : "play.fill", help: video.isPlaying ? "Pause" : "Play") {
                            video.perform(.togglePlayPause)
                        }
                        button("xmark", help: "Close Player") { video.perform(.closeAndPause) }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.black.opacity(0.45), in: Capsule())
                    .transition(.opacity)
                }
            }
            .clipped()
            .onHover { hovering in withAnimation(.easeOut(duration: 0.15)) { isHovering = hovering } }
            LiveVideoPanelSourceLine(label: model.videoSourceLabel(for: tab))
        }
        .ignoresSafeArea()
    }

    private func backToTab() {
        model.showPrivateTab(tab.id, in: window)
        video.perform(.backToTab)
    }

    private func button(_ systemName: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 15)).foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }
}

/// The panel's source line under the picture: the same strip in a tab's panel and a private tab's.
struct LiveVideoPanelSourceLine: View {
    let label: VideoSourceLabel

    var body: some View {
        VideoSourceLine(label: label)
            .frame(height: LiveVideoPanelLayout.sourceLineHeight)
            .background(Color(white: 0.11))
    }
}

private extension View {
    /// A drag over the picture moves the panel (`LiveVideoPanelController.drag`): began, then ended.
    func panelDrag(_ onDrag: @escaping (Bool) -> Void) -> some View {
        simultaneousGesture(DragGesture(minimumDistance: 4)
            .onChanged { _ in onDrag(false) }
            .onEnded { _ in onDrag(true) })
    }
}

private extension NSRect {
    var area: CGFloat { isNull || isEmpty ? 0 : width * height }
}
