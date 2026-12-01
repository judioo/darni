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

    /// The first `CALayerHost` under `layer`, depth first.
    static func remoteLayer(in layer: CALayer) -> CALayer? {
        if let hostClass = NSClassFromString("CALayerHost"), layer.isKind(of: hostClass) { return layer }
        for sublayer in layer.sublayers ?? [] {
            if let found = remoteLayer(in: sublayer) { return found }
        }
        return nil
    }
}
