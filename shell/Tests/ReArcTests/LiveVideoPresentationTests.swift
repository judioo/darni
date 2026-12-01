import AppKit
import SwiftUI
import XCTest
@testable import ReArc

/// The black sidebar and panel video of builds 500 to 1615: the engine's
/// overlay view was flipped, so the layer that stands for the GPU process's
/// picture (a `CALayerHost`) started at the view's bottom-left corner and the
/// picture was drawn below the view. The engine's read-back is the
/// compositor's copy and saw the video all along; `LiveVideoPresentation`
/// reads the layers the shell's view presents. These views are built the
/// way the engine builds its own (`HostVideoOverlay`, `ui::DisplayCALayerTree`).
final class LiveVideoPresentationTests: XCTestCase {
    /// The engine's overlay view: layer-hosting, with Chromium's flipped
    /// layer inside its root layer and the remote layer at that layer's origin.
    private final class EngineView: NSView {
        private let flips: Bool
        let chromiumLayer = CALayer()

        init(flipped: Bool, frame: NSRect = NSRect(x: 0, y: 0, width: 320, height: 180)) {
            flips = flipped
            super.init(frame: frame)
            let background = CALayer()
            chromiumLayer.isGeometryFlipped = true
            chromiumLayer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
            chromiumLayer.anchorPoint = .zero
            background.addSublayer(chromiumLayer)
            layer = background
            wantsLayer = true
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override var isFlipped: Bool { flips }

        /// The first frame: `DisplayCALayerTree::GotCALayerFrame`.
        func presentRemoteLayer() throws -> CALayer {
            let hostClass = try XCTUnwrap(NSClassFromString("CALayerHost") as? CALayer.Type)
            let remote = hostClass.init()
            remote.anchorPoint = .zero
            remote.autoresizingMask = [.layerMaxXMargin, .layerMaxYMargin]
            chromiumLayer.addSublayer(remote)
            return remote
        }
    }

    /// A window that is never ordered in, with the view in a host as the sidebar card and the panel have it.
    private func place(_ view: NSView, inFlippedHost: Bool) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.borderless],
                              backing: .buffered, defer: true)
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        content.wantsLayer = true
        window.contentView = content
        let host: NSView = inFlippedHost ? LiveVideoContainerView(owner: .sidebar) : NSView()
        host.frame = NSRect(x: 40, y: 60, width: 320, height: 180)
        content.addSubview(host)
        view.frame = host.bounds
        host.addSubview(view)
        window.displayIfNeeded()
        CATransaction.flush()
        return window
    }

    func testTheShippedFlippedViewDrawsThePictureBelowItself() throws {
        for inFlippedHost in [true, false] {
            let view = EngineView(flipped: true)
            let window = place(view, inFlippedHost: inFlippedHost)
            _ = try view.presentRemoteLayer()
            let presentation = LiveVideoPresentation.of(view)
            XCTAssertEqual(presentation, .outsideView(origin: CGPoint(x: 0, y: 180), expected: .zero),
                           "the remote layer starts at the bottom-left corner (host flipped: \(inFlippedHost))")
            XCTAssertTrue(presentation.losesThePicture, "the shell shows the still and keeps the strip")
            _ = window
        }
    }

    func testAnUnflippedViewPutsThePictureInItself() throws {
        for inFlippedHost in [true, false] {
            let view = EngineView(flipped: false)
            let window = place(view, inFlippedHost: inFlippedHost)
            XCTAssertEqual(LiveVideoPresentation.of(view), .noRemoteLayer, "no frame yet")
            XCTAssertFalse(LiveVideoPresentation.noRemoteLayer.losesThePicture, "not presenting yet is not a lost picture")
            _ = try view.presentRemoteLayer()
            XCTAssertEqual(LiveVideoPresentation.of(view), .inView, "host flipped: \(inFlippedHost)")
            XCTAssertFalse(LiveVideoPresentation.inView.losesThePicture)

            // The card's height follows the video's shape and the panel is resized by hand.
            view.superview?.setFrameSize(NSSize(width: 240, height: 135))
            view.frame = view.superview?.bounds ?? .zero
            CATransaction.flush()
            XCTAssertEqual(view.layer?.bounds.size, CGSize(width: 240, height: 135))
            XCTAssertEqual(LiveVideoPresentation.of(view), .inView, "after a resize (host flipped: \(inFlippedHost))")
            _ = window
        }
    }

    func testTheFlippedViewStaysWrongAtEverySize() throws {
        let view = EngineView(flipped: true)
        let window = place(view, inFlippedHost: true)
        _ = try view.presentRemoteLayer()
        view.superview?.setFrameSize(NSSize(width: 240, height: 135))
        view.frame = view.superview?.bounds ?? .zero
        CATransaction.flush()
        XCTAssertEqual(LiveVideoPresentation.of(view), .outsideView(origin: CGPoint(x: 0, y: 135), expected: .zero))
        _ = window
    }

    func testAHiddenLayerOnTheWayLosesThePicture() throws {
        let view = EngineView(flipped: false)
        let window = place(view, inFlippedHost: true)
        let remote = try view.presentRemoteLayer()
        view.chromiumLayer.isHidden = true
        XCTAssertEqual(LiveVideoPresentation.of(view), .hidden)
        XCTAssertTrue(LiveVideoPresentation.hidden.losesThePicture)
        view.chromiumLayer.isHidden = false
        remote.opacity = 0
        XCTAssertEqual(LiveVideoPresentation.of(view), .hidden)
        remote.opacity = 1
        XCTAssertEqual(LiveVideoPresentation.of(view), .inView)
        _ = window
    }

    /// A live video for the shell's own host views.
    private final class FakeVideo: LiveVideoHandle {
        let overlayID: UInt64 = 1
        let view: NSView
        var naturalSize: CGSize? = CGSize(width: 320, height: 180)
        var isPlaying = true
        var hasEnded = false
        var isMuted = false
        var canSkipTracks: (previous: Bool, next: Bool) = (false, false)
        var canHangUp = false
        var duration: Double?
        var hasFirstFrame = false
        init(view: NSView) { self.view = view }
        func position(at date: Date) -> Double? { nil }
        func readPixel(_ completion: @escaping (UInt32?) -> Void) { completion(nil) }
        func perform(_ action: LiveVideoAction) {}
        func seek(to seconds: Double) {}
        func reportScreenFrame(_ rect: CGRect) {}
    }

    private func host<Content: View>(_ content: Content) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.borderless],
                              backing: .buffered, defer: true)
        let hosting = NSHostingView(rootView: content.frame(width: 320, height: 180))
        hosting.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        CATransaction.flush()
        return window
    }

    /// The shell's own host puts the engine's view where its picture shows,
    /// before the engine has reported a first frame: that event can come
    /// seconds late, and the card that waited for it showed black meanwhile.
    func testTheShellsHostShowsTheVideoWithoutWaitingForTheFirstFrameEvent() throws {
        let view = EngineView(flipped: false)
        _ = try view.presentRemoteLayer()
        let video = FakeVideo(view: view)
        XCTAssertFalse(video.hasFirstFrame)
        let window = host(LiveVideoHostView(video: video, owner: .sidebar))
        XCTAssertNotNil(view.window, "the host adopted the engine's view")
        XCTAssertEqual(view.frame.size, CGSize(width: 320, height: 180))
        XCTAssertEqual(LiveVideoPresentation.of(view), .inView)
        _ = window
    }

    /// A host that keeps the view clear (the card's old wait for the first frame) is a lost picture too.
    func testAHostThatKeepsTheViewClearLosesThePicture() throws {
        let view = EngineView(flipped: false)
        _ = try view.presentRemoteLayer()
        let window = host(LiveVideoHostView(video: FakeVideo(view: view), owner: .sidebar).opacity(0))
        XCTAssertNotNil(view.window)
        XCTAssertEqual(LiveVideoPresentation.of(view), .hidden)
        _ = window
    }

    func testAViewWithoutLayersOrARemoteLayerReportsNone() {
        XCTAssertEqual(LiveVideoPresentation.of(NSView(frame: NSRect(x: 0, y: 0, width: 10, height: 10))), .noRemoteLayer)
        let plain = NSView(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
        plain.wantsLayer = true
        plain.layer?.addSublayer(CALayer())
        XCTAssertEqual(LiveVideoPresentation.of(plain), .noRemoteLayer, "an IOSurface layer (software compositing) is not judged")
    }
}
