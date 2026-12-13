import QuartzCore
import SwiftUI
import SidebarModel

/// The sidebar's spring (`SpacePaging.Spring.click`: settles in about 0.25 s
/// with no overshoot), for motion that should feel like a space switch.
enum SidebarMotion {
    static func spring(response: Double = SpacePaging.Spring.click.response) -> Animation {
        .spring(response: response, dampingFraction: SpacePaging.Spring.click.dampingFraction)
    }

    /// The same spring for a layer's `keyPath` (Core Animation), for motion that is not SwiftUI's:
    /// the stiffness and damping of that response and damping fraction for a mass of 1, running
    /// until it has settled. One source for the sidebar's spring, whichever draws it.
    static func caSpring(for keyPath: String, response: Double = SpacePaging.Spring.click.response) -> CASpringAnimation {
        let omega = 2 * Double.pi / response
        let animation = CASpringAnimation(keyPath: keyPath)
        animation.mass = 1
        animation.stiffness = CGFloat(omega * omega)
        animation.damping = CGFloat(2 * SpacePaging.Spring.click.dampingFraction * omega)
        animation.duration = animation.settlingDuration
        return animation
    }

    /// The spring, or a plain fade of the same length under Reduce Motion.
    static func spring(response: Double = SpacePaging.Spring.click.response, reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeOut(duration: min(response, 0.15)) : spring(response: response)
    }
}
