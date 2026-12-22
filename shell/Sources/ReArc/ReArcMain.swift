import Foundation
import SidebarModel

/// Process entry. The Chromium path must branch before any NSApplication or
/// SwiftUI `App.main` exists (engine/docs/C-ABI.md "Linking and startup");
/// everything else is the unchanged WebKit app.
@main
enum ReArcMain {
    @MainActor
    static func main() {
        // An update's prewarm run (UpdatePrewarm.swift): exits before anything else, so it opens no
        // preference, profile, keychain item, window or connection. Only the loader runs before it.
        UpdatePrewarm.exitIfPrewarmRun()
        // A log line to a closed pipe must not end ReArc: Chromium ignores SIGPIPE once the
        // engine is up, and this covers the lines written before that (security AG-02).
        signal(SIGPIPE, SIG_IGN)
        // Before anything else (RC-0.1.0-602 T-04): a shipped bundle runs only on its own data.
        if let refusal = ShippedBuild.launchRefusal(arguments: CommandLine.arguments, environment: ProcessInfo.processInfo.environment) {
            StandardError.write("ReArc: \(refusal)\n")
            exit(64)
        }
        // A verify copy never opens the person's data folder (it runs on the mock keychain).
        if let refusal = VerifyCopyData.launchRefusal(arguments: CommandLine.arguments, environment: ProcessInfo.processInfo.environment) {
            StandardError.write("ReArc: \(refusal)\n")
            exit(64)
        }
        // A read-only timing of the look at iCloud's sidebar; exits.
        CloudLookProbe.runIfAsked()
        // A relaunch helper only waits for the old ReArc to quit and opens this bundle again.
        ReArcRelaunch.runHelperIfAsked()
        PerfSignposts.launchEvent("Main")
        // Before anything reads ShellDataLocation (a reopen from System Settings carries no environment).
        FirstRunOnboarding.applyResumeTicketAtLaunch()
        let info = Bundle.main.infoDictionary
        LaunchArgumentDefaults.drop(isRelease: info?["ReArcRelease"] as? Bool == true)
        let chromiumOwnsApplication = EngineLaunchOptions.applicationClassRequiresChromium(infoDictionary: info) {
            NSClassFromString($0) != nil
        }
        let parsed = EngineLaunchOptions.parse(
            arguments: CommandLine.arguments,
            environment: ProcessInfo.processInfo.environment,
            infoDictionary: info
        )
        let options = parsed.resolvingApplicationClass(requiresChromium: chromiumOwnsApplication)
        // Before any window: a run that isn't the person's saves no frame under the person's names.
        WindowFrameIsolation.decide(selfTest: options.selfTest, launchProbe: options.launchProbePath != nil, bench: options.bench != nil)
        // Before the engine or any window: a run that isn't the person's (QA, verify and clip copies,
        // the self-test) copies and pastes on a private board, the engine's own clipboard included.
        AppPasteboard.installStandIn()
        if let refusal = options.verificationRefusal {
            StandardError.write("ReArc: \(refusal)\nSELFTEST FAIL: verification refused\n")
            exit(64)
        }
        if options.source == .applicationClass {
            StandardError.write(("ReArc: this bundle's application class is Chromium's \(EngineLaunchOptions.chromiumApplicationClass); "
                + "using the Chromium engine (the WebKit path cannot start here).\n"))
        }
        // Links from other apps (ReArc as the default browser), both engines.
        if !options.selfTest && options.bench == nil { ExternalLinkRouter.shared.install() }
        if options.engine == .chromium {
            #if REARC_CHROMIUM
            ChromiumHost.launch(options)
            #else
            unavailableChromium(options, reason: "this binary was built without Chromium (see scripts/bundle-chromium.sh)")
            #endif
        }
        if chromiumOwnsApplication {
            // NSApplicationMain would instantiate BrowserCrApplication and abort; exit cleanly instead.
            StandardError.write("ReArc: Chromium is unavailable in a Chromium bundle; cannot start the WebKit path here.\n")
            exit(70)
        }
        ReArcApp.main()
    }

    /// Falls back to WebKit, except for the self-test, which only proves Chromium.
    static func unavailableChromium(_ options: EngineLaunchOptions, reason: String) {
        StandardError.write("ReArc: Chromium engine requested but \(reason); using WebKit.\n")
        if options.selfTest {
            StandardError.write("SELFTEST FAIL: Chromium engine unavailable\n")
            exit(2)
        }
    }
}

/// Foundation reads `-Key value` launch arguments into UserDefaults' argument domain, so one
/// launch could turn off the breach check or switch update channels for good (the shell writes
/// those values on). A shipped build drops that domain before anything reads a preference
/// (security RC-0.1.0-544 N-05); development builds keep it for testing.
enum LaunchArgumentDefaults {
    static func drop(isRelease: Bool, defaults: UserDefaults = .standard) {
        guard isRelease else { return }
        // removeVolatileDomain leaves the argument values readable; an empty domain replaces them.
        defaults.setVolatileDomain([:], forName: UserDefaults.argumentDomain)
    }
}
