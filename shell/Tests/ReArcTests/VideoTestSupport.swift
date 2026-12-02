import AppKit
import Combine
import SwiftUI
import XCTest
@testable import ReArc
@testable import SidebarModel

/// A tab's engine as the video tests drive it: it says whether the person has
/// acted on its page, records each Picture in Picture request the shell
/// makes, and can hold a shell-hosted video (`liveVideo`).
final class VideoEngine: WebEngine, PageActivationReporting, LiveVideoProviding, PageCloseReporting {
    var currentURL: URL?
    var pageTitle: String?
    var isLoading = false
    var loadProgress = 1.0
    var isCrashed = false
    var canGoBack = false
    var canGoForward = false
    var securityState = WebSecurityState.secure
    var faviconData: Data?
    var pageColor: PageColor?
    var mediaState = WebMediaState.silent
    var mediaStatePublisher: AnyPublisher<WebMediaState, Never> { Empty().eraseToAnyPublisher() }
    var linkPeekHandler: ((URL) -> Void)?
    var automaticPeekSourceURL: URL?
    var zoomFactor = 1.0
    let pagePrompts = PagePromptCenter()

    /// The page's sticky user activation: a click or a key of the person's on it.
    var personActed: Bool
    /// How often the shell asked.
    var activationQuestions = 0
    /// Each `setPictureInPicture` the shell asked for, in order.
    var pipRequests: [Bool] = []
    var liveVideo: (any LiveVideoHandle)?
    /// How the page went away without the shell, once it has (PK-01); nil while it is there.
    var closedPage: PageClose?
    /// Every address the shell asked this engine to load, in order.
    var loads: [URL] = []

    init(url: URL, personActed: Bool = true) {
        currentURL = url
        self.personActed = personActed
    }

    func hasPersonActivation(_ completion: @escaping (Bool) -> Void) {
        activationQuestions += 1
        completion(personActed)
    }

    func load(_ url: URL) { loads.append(url); currentURL = url }
    func reload(ignoringCache: Bool) {}
    func stopLoading() {}
    func goBack() {}
    func goForward() {}
    func setMuted(_ muted: Bool) {}
    func togglePlayPause() {}
    func skipToNextTrack() {}
    func skipToPreviousTrack() {}
    func pauseAllMedia() {}
    func setPictureInPicture(_ active: Bool) { pipRequests.append(active) }
    func setZoomFactor(_ factor: Double) {}
    func makeView() -> AnyView { AnyView(EmptyView()) }
    func installBoosts(_ entries: [BoostRuntimeEntry]) {}
    func refreshBoostsOnPage() {}
    func captureSnapshot(scope: CaptureScope) async throws -> Data { Data() }
}

/// A shell-hosted video: any view, and a record of what the shell told it.
final class FakeLiveVideo: LiveVideoHandle {
    let overlayID: UInt64
    let view: NSView
    var naturalSize: CGSize? = CGSize(width: 320, height: 180)
    var isPlaying = true
    var hasEnded = false
    var isMuted = false
    var canSkipTracks: (previous: Bool, next: Bool) = (false, false)
    var canHangUp = false
    var duration: Double?
    var hasFirstFrame = false
    var actions: [LiveVideoAction] = []

    init(overlayID: UInt64 = 1, view: NSView = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 180))) {
        self.overlayID = overlayID
        self.view = view
    }

    func position(at date: Date) -> Double? { nil }
    func readPixel(_ completion: @escaping (UInt32?) -> Void) { completion(nil) }
    func perform(_ action: LiveVideoAction) { actions.append(action) }
    func seek(to seconds: Double) {}
    func reportScreenFrame(_ rect: CGRect) {}
}

/// What pages report, for the video tests.
enum VideoMedia {
    /// A video the person hears.
    static let heard = WebMediaState(isPlaying: true, isAudible: true, canPictureInPicture: true)
    /// The same in the engine's own Picture in Picture window.
    static let inOwnWindow = WebMediaState(isPlaying: true, isAudible: true, canPictureInPicture: true, isPictureInPicture: true)
    /// The same as a live video in a shell view.
    static let inShellView = WebMediaState(isPlaying: true, isAudible: true, canPictureInPicture: true, isPictureInPicture: true,
                                           hasLiveVideo: true)
}

/// A model with a video tab on screen (its engine a `VideoEngine`), another
/// tab to leave for, and a tab that was never on screen.
struct VideoFixture {
    let model: BrowserViewModel
    let video: SidebarModel.Tab
    let other: SidebarModel.Tab
    let background: SidebarModel.Tab
    let engine: VideoEngine
    let backgroundEngine: VideoEngine

    static func makeModel(_ store: SidebarStore, name: String = "video") -> BrowserViewModel {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("rearc-\(name)-\(UUID().uuidString)")
        let model = BrowserViewModel(
            store: store,
            persistence: SidebarFilePersistence(fileURL: directory.appendingPathComponent("sidebar.json")),
            syncEngine: LocalSyncEngine(),
            faviconStore: FaviconStore(directory: nil)
        )
        model.tabUnloadDefaults = UserDefaults(suiteName: "rearc-\(name)-\(UUID().uuidString)")!
        model.externalLinkDefaults = UserDefaults(suiteName: "rearc-\(name)-links-\(UUID().uuidString)")!
        return model
    }

    /// `personActed`: the page has the person's activation when its video starts. `plays`: the video starts now, with sound.
    init(_ mode: VideoLeaveMode, sidebarVideo: Bool = false, personActed: Bool = true, plays: Bool = true) {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        video = store.addTab(kind: .today, title: "Video", url: URL(string: "https://video.test/watch")!)
        other = store.addTab(kind: .today, title: "News", url: URL(string: "https://news.test")!)
        background = store.addTab(kind: .today, title: "Ads", url: URL(string: "https://ads.test")!)
        store.selectTab(video.id)
        model = Self.makeModel(store)
        engine = VideoEngine(url: video.url, personActed: personActed)
        backgroundEngine = VideoEngine(url: background.url)
        model.engineHost.adopt(engine, for: video, profileID: model.profileID(for: video))
        model.engineHost.adopt(backgroundEngine, for: background, profileID: model.profileID(for: background))
        model.engineHost.liveVideoSupportOverride = sidebarVideo
        model.videoLeaveMode = mode
        model.loadSelectedIfNeeded()
        if plays { model.mediaStateByTab[video.id] = VideoMedia.heard }
    }

    /// The person switches to the other tab: a key or a button of theirs, then the switch.
    func leave(at now: Date = Date()) {
        model.noteUserInput(at: now)
        model.selectTab(other.id)
    }

    /// The person comes back to the video's tab.
    func comeBack() {
        model.noteUserInput()
        model.selectTab(video.id)
    }

    /// The engine reports the Picture in Picture it was asked for: its own window, or a shell view holding `video`.
    @discardableResult
    func enterReported(live: Bool) -> FakeLiveVideo? {
        let hosted = live ? FakeLiveVideo() : nil
        engine.liveVideo = hosted
        model.mediaStateByTab[video.id] = live ? VideoMedia.inShellView : VideoMedia.inOwnWindow
        return hosted
    }
}

/// The engine's overlay view as `HostVideoOverlay` builds it: layer-hosting, with
/// `ui::DisplayCALayerTree`'s flipped layer inside its root layer and the remote
/// layer (a real `CALayerHost`) at that layer's origin. `flipped`: the view every
/// engine before tab/118 had.
final class EngineLayerView: NSView {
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
