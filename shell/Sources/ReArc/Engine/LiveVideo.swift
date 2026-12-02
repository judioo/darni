import AppKit

/// `ReArcVideoOverlayAction` actions (ABI 1.43, `pip_embedded`).
enum LiveVideoAction: UInt32 {
    case togglePlayPause = 0, nextTrack, previousTrack, skipAd
    case toggleMicrophone, toggleCamera, hangUp
    /// Ends the session and shows the tab (PiP phase 2 follows).
    case backToTab
    case close, closeAndPause, play, pause, mute, unmute
}

/// A tab's Picture in Picture video, rendered by the engine into a view the
/// shell places (Chromium's video-PiP surface, MINI-PLAYER.md option b). The
/// same view moves between the sidebar card and the floating panel. Main thread only.
protocol LiveVideoHandle: AnyObject {
    var overlayID: UInt64 { get }
    var view: NSView { get }
    /// Video pixels; nil until the engine reports them.
    var naturalSize: CGSize? { get }
    var isPlaying: Bool { get }
    var hasEnded: Bool { get }
    var isMuted: Bool { get }
    var canSkipTracks: (previous: Bool, next: Bool) { get }
    /// The page handles the media session "hangup" action (a call in PiP).
    var canHangUp: Bool { get }
    /// Seconds; nil without a position (or a live stream).
    var duration: Double? { get }
    func position(at date: Date) -> Double?
    /// The first frame arrived since the session started.
    var hasFirstFrame: Bool { get }
    /// The centre pixel of the composited view as 0xRRGGBBAA, nil when it is
    /// not drawing (self-test, diagnostics). Asynchronous; main thread.
    func readPixel(_ completion: @escaping (UInt32?) -> Void)
    func perform(_ action: LiveVideoAction)
    func seek(to seconds: Double)
    /// The view's rect in screen points, top-left origin (sizes the decoded video).
    func reportScreenFrame(_ rect: CGRect)
}

/// Engines whose PiP video plays in a shell view (Chromium `pip_embedded`).
protocol LiveVideoProviding: AnyObject {
    var liveVideo: (any LiveVideoHandle)? { get }
}

/// Where the engine's picture lands in a live video's view, read from the
/// view's own layer tree: what the shell's layer presents, not the
/// compositor's copy of it (`readPixel`).
///
/// Chromium shows a compositor's output through a `CALayerHost`: a layer
/// with no size that stands for the GPU process's layer tree. That tree is
/// drawn from the host layer's origin to the right and down the screen,
/// whatever flips lie above the host (`preservesFlip` is off). So the
/// picture covers the view only when the host's origin is the view's
/// top-left corner. From 500 to 1615 it was the bottom-left one: the
/// engine's view was flipped, AppKit flipped its layer for that, and
/// Chromium's own flipped layer inside turned it back. The picture was drawn
/// below the view, the view showed its black background, and the read-back,
/// which never looks at these layers, went on seeing the video.
enum LiveVideoPresentation: Equatable {
    /// The remote layer starts at the view's top-left corner.
    case inView
    /// The remote layer starts elsewhere (points, in the view's layer): the
    /// picture is drawn beside the view, which shows its own black.
    case outsideView(origin: CGPoint, expected: CGPoint)
    /// The remote layer, or a layer above it up to the window's, is hidden or
    /// clear: the engine's own, or a host that keeps the view out of sight.
    case hidden
    /// No remote layer in the view: nothing presented yet, or the engine
    /// draws another way (an IOSurface layer, software compositing).
    case noRemoteLayer

    /// The picture is on its way to the screen and cannot be seen in the view.
    var losesThePicture: Bool {
        switch self {
        case .outsideView, .hidden: true
        case .inView, .noRemoteLayer: false
        }
    }

    /// The presentation once the engine has had time to present: a view that has just moved to a
    /// new window (the floating panel) has no remote layer until the engine's first frame there
    /// (overlay event `firstFrame`). Run 5i of the 12-03 engine (12-03 01:30) checked a private
    /// tab's panel 0.24 s before that frame and read `noRemoteLayer`. Polls `probe` until it is not
    /// `noRemoteLayer`, at most `timeout`; returns the last answer, so a view still without its
    /// layer after the wait is still `noRemoteLayer` (and fails the check that reads it).
    @MainActor
    static func awaitingFirstFrame(timeout: TimeInterval = 12, poll: TimeInterval = 0.1,
                                   _ probe: () -> LiveVideoPresentation) async -> LiveVideoPresentation {
        let deadline = Date().addingTimeInterval(timeout)
        var presentation = probe()
        while presentation == .noRemoteLayer, Date() < deadline {
            try? await Task.sleep(nanoseconds: UInt64(poll * 1_000_000_000))
            presentation = probe()
        }
        return presentation
    }

    static func of(_ view: NSView) -> LiveVideoPresentation {
        guard let root = view.layer, let host = remoteLayer(in: root) else { return .noRemoteLayer }
        var layer: CALayer? = host
        while let current = layer {
            if current.isHidden || current.opacity == 0 { return .hidden }
            layer = current.superlayer
        }
        let origin = host.convert(CGPoint.zero, to: root)
        // The root's coordinates run down the screen when the flips on it and above it leave one.
        let expected = CGPoint(x: root.bounds.minX, y: root.contentsAreFlipped() ? root.bounds.minY : root.bounds.maxY)
        let inView = abs(origin.x - expected.x) <= 0.5 && abs(origin.y - expected.y) <= 0.5
        return inView ? .inView : .outsideView(origin: origin, expected: expected)
    }

    /// The picture's rect in the view's own coordinates: the view's size (the
    /// size the engine composes at), drawn to the right and down the screen
    /// from the remote layer's origin. Nil without a remote layer.
    static func pictureFrame(in view: NSView) -> CGRect? {
        guard let root = view.layer, let host = remoteLayer(in: root) else { return nil }
        let origin = host.convert(CGPoint.zero, to: root)
        let size = root.bounds.size
        return root.contentsAreFlipped()
            ? CGRect(origin: origin, size: size)
            : CGRect(x: origin.x, y: origin.y - size.height, width: size.width, height: size.height)
    }

    /// Whether a page's picture can reach anything of Darni's: it must lie
    /// inside the shell's own host view (the engine view's superview: the
    /// sidebar card's or the panel's `LiveVideoContainerView`), and that view
    /// must cut whatever goes past its bounds (security
    /// PRE-video-leave-modes-tab-118.md §3). The engine decides where its
    /// layers sit; the cut is the shell's and holds whatever the engine does.
    enum Containment: Equatable {
        /// The picture is inside the host, and the host cuts at its bounds.
        case clippedInsideHost
        /// The host cuts at its bounds, and the picture lies (partly) outside them: not seen, and misplaced.
        case outsideHost(picture: CGRect, host: CGRect)
        /// The host would let a picture past its bounds show.
        case hostDoesNotClip
        case noHost
        case noRemoteLayer
    }

    static func containment(of view: NSView) -> Containment {
        guard let host = view.superview else { return .noHost }
        guard host.layer?.masksToBounds == true else { return .hostDoesNotClip }
        guard let picture = pictureFrame(in: view) else { return .noRemoteLayer }
        let inHost = view.convert(picture, to: host)
        return host.bounds.insetBy(dx: -0.5, dy: -0.5).contains(inHost)
            ? .clippedInsideHost : .outsideHost(picture: inHost, host: host.bounds)
    }

    /// The first `CALayerHost` under `layer`, depth first.
    static func remoteLayer(in layer: CALayer) -> CALayer? {
        if let hostClass = NSClassFromString("CALayerHost"), layer.isKind(of: hostClass) { return layer }
        for sublayer in layer.sublayers ?? [] {
            if let found = remoteLayer(in: sublayer) { return found }
        }
        return nil
    }
}
