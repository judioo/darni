import Foundation

/// Whether the browser window is visible to the user (occlusion trigger input).
public enum WindowOcclusionState: Equatable, Sendable {
    case visible
    /// Window is fully covered by other windows (Arc: autoPictureInPictureOnWindowOccluded).
    case fullyOccluded
}

public enum AutoPiPHostPreference: Equatable, Codable, Sendable {
    case enabled
    case disabled
    case snoozedUntil(Date)
}

public struct AutoPiPPolicyState: Equatable, Codable, Sendable {
    public var perHost: [String: AutoPiPHostPreference]

    public init(perHost: [String: AutoPiPHostPreference] = [:]) {
        self.perHost = perHost
    }
}

public enum AutoPiPDecision: Equatable, Sendable {
    case trigger
    case suppress(reason: String)
}

/// Pure auto-PiP decisions: window occlusion (Arc
/// `autoPictureInPictureOnWindowOccluded`) and switching away from a tab
/// whose video plays (Arc's automatic Picture in Picture).
public enum AutoPiPPolicy {

    public static func effectiveHostPreference(
        host: String,
        settings: AutoPiPPolicyState,
        now: Date
    ) -> AutoPiPHostPreference {
        guard let stored = settings.perHost[host] else { return .enabled }
        switch stored {
        case .snoozedUntil(let deadline):
            return now < deadline ? .snoozedUntil(deadline) : .enabled
        case .enabled, .disabled:
            return stored
        }
    }

    /// What a tab's page must have for its video to leave the page by itself
    /// (security PRE-video-leave-modes-tab-118.md §2, as Chrome's automatic
    /// Picture in Picture asks): no page puts a picture on screen outside its
    /// tab unless the person is hearing it and started it.
    public enum Refusal: String, Equatable, Sendable {
        /// Nothing plays that Picture in Picture can take.
        case noVideo = "no playing video"
        /// No sound: a muted video, or a tab the person muted.
        case silent = "no sound"
        /// Playback began with no act of the person on that page (an autoplaying video).
        case notStartedByPerson = "not started by the person"
    }

    /// How long after the person's key, button or swipe in a Darni window a
    /// tab change still counts as theirs. A close that waits for the page's
    /// "Leave site?" is answered with another click.
    public static let personActWindow: TimeInterval = 2

    /// The person acted in Darni less than `personActWindow` ago. No act on
    /// record, or a clock that went back, is not theirs: the safe side.
    public static func isPersonsAct(lastAct: Date?, now: Date) -> Bool {
        guard let lastAct else { return false }
        let since = now.timeIntervalSince(lastAct)
        return since >= 0 && since < personActWindow
    }

    /// Why this tab's video may not leave its page by itself; nil when it may.
    /// A call (camera or microphone live) stands for the playing video and
    /// its sound: its tiles need not report either. The person's act on the
    /// page is asked of a call too.
    public static func refusal(state: WebMediaState?, inCall: Bool, isMutedByPerson: Bool, startedByPerson: Bool) -> Refusal? {
        guard let state, state.canPictureInPicture, !state.isPictureInPicture, state.isPlaying || inCall else { return .noVideo }
        if !inCall, !state.isAudible || isMutedByPerson { return .silent }
        return startedByPerson ? nil : .notStartedByPerson
    }

    public static func shouldAutoPiP(
        host: String?,
        occlusionState: WindowOcclusionState,
        now: Date,
        refusal: Refusal?,
        settings: AutoPiPPolicyState
    ) -> AutoPiPDecision {
        guard let host, !host.isEmpty else {
            return .suppress(reason: "no host")
        }
        if let refusal {
            return .suppress(reason: refusal.rawValue)
        }
        guard occlusionState == .fullyOccluded else {
            return .suppress(reason: "window not fully occluded")
        }
        switch effectiveHostPreference(host: host, settings: settings, now: now) {
        case .disabled:
            return .suppress(reason: "host disabled")
        case .snoozedUntil:
            return .suppress(reason: "host snoozed")
        case .enabled:
            return .trigger
        }
    }

    public static func snooze(host: String, from settings: AutoPiPPolicyState, now: Date, duration: TimeInterval) -> AutoPiPPolicyState {
        var copy = settings
        copy.perHost[host] = .snoozedUntil(now.addingTimeInterval(duration))
        return copy
    }

    /// Switching tabs: the tab that left the screen with a playing video goes
    /// into Picture in Picture (one at a time: the engine keeps a single PiP
    /// window), and a tab ReArc put there leaves it when it is shown again.
    /// A tab in a call (`inCall`: camera or microphone capturing) qualifies
    /// without a playing video and goes first, as Arc does for Google Meet:
    /// a call's tiles need not report playback, and losing sight of the call
    /// matters more than of a video.
    ///
    /// A video leaves its page this way only when all of `refusal` holds for
    /// it (it plays with sound, or its tab is in a call; `startedByPerson`:
    /// playback began after the person acted on that page; `mutedByPerson`:
    /// not a tab the person muted) and `leftByPerson`: the person took the
    /// tab off screen (a tab or space switch, a close), not a page, an
    /// extension or another app. Anything else stays with the strip alone.
    /// Coming back never needs a reason.
    public static func tabSwitchPlan(
        previouslyVisible: Set<UUID>,
        nowVisible: Set<UUID>,
        media: [UUID: WebMediaState],
        hosts: [UUID: String],
        autoEntered: Set<UUID>,
        inCall: Set<UUID> = [],
        startedByPerson: Set<UUID>,
        mutedByPerson: Set<UUID>,
        leftByPerson: Bool,
        isEnabled: Bool,
        settings: AutoPiPPolicyState,
        now: Date
    ) -> AutoPiPTabSwitchPlan {
        var plan = AutoPiPTabSwitchPlan()
        plan.exit = nowVisible.subtracting(previouslyVisible)
            .filter { autoEntered.contains($0) && media[$0]?.isPictureInPicture == true }
            .sorted { $0.uuidString < $1.uuidString }
        // A video already in PiP (that is not leaving it now) keeps the window.
        let otherInPiP = media.contains { $0.value.isPictureInPicture && !plan.exit.contains($0.key) }
        guard isEnabled, leftByPerson, !otherInPiP else { return plan }
        let hidden = previouslyVisible.subtracting(nowVisible).sorted { $0.uuidString < $1.uuidString }
        let eligible = hidden.filter { id in
            guard refusal(state: media[id], inCall: inCall.contains(id), isMutedByPerson: mutedByPerson.contains(id),
                          startedByPerson: startedByPerson.contains(id)) == nil,
                  let host = hosts[id], !host.isEmpty else { return false }
            return effectiveHostPreference(host: host, settings: settings, now: now) == .enabled
        }
        // A call first; every other one left here plays with sound.
        plan.enter = eligible.first { inCall.contains($0) } ?? eligible.first
        return plan
    }
}

public struct AutoPiPTabSwitchPlan: Equatable, Sendable {
    /// The hidden tab to put in Picture in Picture.
    public var enter: UUID?
    /// Shown tabs to bring back from Picture in Picture.
    public var exit: [UUID] = []

    public init(enter: UUID? = nil, exit: [UUID] = []) {
        self.enter = enter
        self.exit = exit
    }
}
