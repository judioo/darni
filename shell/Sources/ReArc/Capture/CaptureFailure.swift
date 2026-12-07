import Foundation
import SidebarModel

/// Why a capture was not made, as the person is told (the toast of `BrowserViewModel.captureFailed`).
enum CaptureFailure: Equatable {
    /// The page, or its picture, is over the engine's bounds for one snapshot: 16,384 CSS px a
    /// side, 64 million CSS px, 16 MiB as a PNG (engine/docs/C-ABI.md, snapshots).
    case tooLarge
    /// A page the engine does not let anything read (its own pages).
    case unsupported
    /// The page navigated or went while the capture was being made.
    case pageChanged
    /// No page to capture.
    case noPage
    case other

    /// From an engine status (`ReArcStatus`) of the snapshot call or its callback.
    init(engineStatus: Int32) {
        switch EngineStatusName.name(engineStatus) {
        case "too_large": self = .tooLarge
        case "unsupported": self = .unsupported
        case "cancelled": self = .pageChanged
        case "tab_not_found", "engine_not_ready": self = .noPage
        default: self = .other
        }
    }

    /// From anything a capture threw. Only an error that says what failed is asked; no error's
    /// own text is shown, because that text is the engine's or the system's, not Darni's.
    init(_ error: Error) {
        self = (error as? CaptureFailureReporting)?.captureFailure ?? .other
    }

    func message(scope: CaptureScope) -> String {
        switch self {
        case .tooLarge: return scope == .fullPage ? "This page is too long to capture in full" : "This page is too large to capture"
        case .unsupported: return "This page can’t be captured"
        case .pageChanged: return "The page changed while capturing"
        case .noPage: return "The page is not available"
        case .other: return "The capture could not be made"
        }
    }
}

/// An error of a capture that knows why it failed.
protocol CaptureFailureReporting {
    var captureFailure: CaptureFailure { get }
}
