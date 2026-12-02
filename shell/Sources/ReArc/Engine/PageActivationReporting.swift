import WebKit

/// Engines that can say whether the person has acted on the page a tab shows
/// (a click, a key, a tap): the document's sticky user activation, which only
/// the person's own input sets. The shell asks when playback or a call starts:
/// a video that began with none (an autoplaying one) never leaves its page by
/// itself (`AutoPiPPolicy.refusal`, security PRE-video-leave-modes-tab-118.md §2).
protocol PageActivationReporting: AnyObject {
    /// Answers on the main thread; false when the engine cannot tell.
    func hasPersonActivation(_ completion: @escaping (Bool) -> Void)
}

enum PageActivationScript {
    /// Read in a world of the shell's own, where the page's scripts cannot
    /// replace `navigator.userActivation`; it is the frame's state, the same
    /// in every world. A click in a frame of the page marks the page too.
    static let source = "navigator.userActivation ? navigator.userActivation.hasBeenActive === true : false"
    static let worldName = "rearc.page.activation"

    static func isTrue(_ result: Any?) -> Bool {
        (result as? Bool) == true || (result as? NSNumber)?.boolValue == true
    }
}

extension WKEngine: PageActivationReporting {
    func hasPersonActivation(_ completion: @escaping (Bool) -> Void) {
        webView.evaluateJavaScript(PageActivationScript.source, in: nil, in: .world(name: PageActivationScript.worldName)) { result in
            let acted = (try? result.get()).map(PageActivationScript.isTrue) ?? false
            DispatchQueue.main.async { completion(acted) }
        }
    }
}
