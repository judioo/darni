import Foundation
import SidebarModel

/// Browser-process argv for `ReArcEngineRun`.
///
/// `--use-mock-keychain` makes Chromium encrypt cookies and other Safe Storage
/// data with a fixed in-process key instead of the macOS Keychain item: stored
/// cookies are then effectively unencrypted. It exists only so ad-hoc signed
/// development bundles (whose executable identity changes on every build) do
/// not stall first loads and shutdown on Keychain authorization. It is enabled
/// only by `scripts/bundle-chromium.sh --dev-mock-keychain`, which writes
/// `ReArcDevUseMockKeychain` into a debug bundle's Info.plist, and is refused
/// in release builds of the shell even if the key is present.
///
/// The one other case is a verify copy (`BundleIdentity.verifyIdentifier`,
/// security/PRE-verify-bundle-identifier.md, 2): the "ReArc Safe Storage"
/// item is found by name, not by bundle identifier, so a copy made to be
/// checked would read the person's own item, and with its new identifier
/// macOS would ask them for it. Such a copy always runs on the mock keychain.
/// The product's identifier never does.
enum ChromiumLaunchArguments {
    static let userDataDirFlag = ShellDataLocation.userDataDirFlag + "="
    static let profileDirectoryFlag = "--profile-directory="
    static let mockKeychainSwitch = "--use-mock-keychain"
    static let devMockKeychainInfoKey = "ReArcDevUseMockKeychain"
    /// Engine features that must stay on in every build. Builds 500 to 564 ran Chromium's
    /// field-trial testing config, which switched these on and recorded that in each profile's
    /// keyword database. With the mark present and the feature off, Chromium treats the profile
    /// as rolled back and aborts while loading search engines (build 602 did). The engine runs
    /// the testing config again, so these are on anyway; they stay listed so that a later
    /// engine without it cannot repeat 602. Never remove a feature from this list.
    static let persistedProfileFeatureNames = ["PrepopulatedEnginesMigration", "ApplySearchEngineTypeMigration"]
    /// Engine features ReArc turns on besides those. Nothing here writes anything an older build reads.
    /// - `GetDisplayMediaRequiresUserActivation` (off by default in Chromium): a page may ask
    ///   to share the screen (`getDisplayMedia`) only right after the person clicked or typed on
    ///   it, as in Safari and Firefox. Without it a page could put Darni's sharing sheet up at any
    ///   moment, unasked (found by the release self-test of 1317, the first run of its
    ///   screen-sharing step). It is the base feature that decides: Chrome's web preferences
    ///   follow it, and Blink's runtime feature of the same name alone changes nothing.
    /// - `DisallowLegacyPrefMacFallback` (off by default in Chromium): Chromium keeps a keyed
    ///   hash of each tracked preference (the home page, the default search engine, extension
    ///   settings and more) and resets one whose hash does not fit. With this feature a
    ///   preference whose encrypted hash is missing is not "healed" through the older, weaker
    ///   hash: its own comment calls that protection against downgrade attacks. Chromium 156's
    ///   testing config had it on, so every Darni up to 1517 ran with it; Chromium 159's config
    ///   no longer sets it, so Darni names it (security, 2026-11-29). No format change either way.
    /// - `CompressionDictionaryTransportRequireKnownRootCert` (on by default in Chromium):
    ///   compression dictionaries (shared Brotli/Zstandard) are used only over a connection whose
    ///   certificate chains to a publicly known root, as in Chrome. Chromium 159's testing config
    ///   turns it off, which would let a dictionary ride a connection an enterprise or local root
    ///   intercepts (security NA-04 review, 12-02, low). Darni names it so Chrome's default holds.
    ///   Nothing persisted.
    static let enabledEngineFeatureNames = ["GetDisplayMediaRequiresUserActivation", "DisallowLegacyPrefMacFallback",
                                            "CompressionDictionaryTransportRequireKnownRootCert"]
    /// The one `--enable-features` every launch passes (Chromium keeps the last).
    static let enabledEngineFeatures = "--enable-features=" + (persistedProfileFeatureNames + enabledEngineFeatureNames).joined(separator: ",")
    /// The engine features ReArc turns off. Neither writes anything an older build reads.
    /// - `SafeBrowsingLocalListsUseSBv5`, from the testing config: Safe Browsing's v5 list
    ///   protocol, which Google answers with 404 for ReArc's key, so no threat list would ever
    ///   arrive (544, 564). The v4 lists live in the same folder.
    /// - `LazyBrowserInterfaceBroker`, on by default in Chromium 156: with it, a frame's
    ///   interface broker can be destroyed while a prerendering page still holds callbacks
    ///   into it (CVE-2026-121035, fixed upstream in 157 by 403a04e98, not in 156). Off, the
    ///   broker lives as long as its frame, as it did before the feature. Remove it when the
    ///   engine has that fix.
    /// - `PreemptiveSodaDownload`, from the testing config (off by default in Chromium): with
    ///   it, every new profile downloads the speech recognition library and a language pack at
    ///   its first start, for Live Caption, which nobody has turned on: about 220 MB on disk and
    ///   as much again in the component cache, and the CPU and network to fetch and unpack it
    ///   (the performance check of 1164 measured that as idle CPU). Off, the library is
    ///   fetched when Live Caption is turned on, as in Chrome. A profile that already has it
    ///   keeps it until Chromium's own 30-day unused timer removes it; the feature's
    ///   preferences are read the same way with it off.
    /// - `RemoveOldDownloadsFromHistory`, from the testing config since Chromium 159 (off by
    ///   default in Chromium): with it, Chromium deletes from the history every finished
    ///   download that started more than 90 days ago, at the first download history load of a
    ///   session. Darni keeps the whole download history (the older rows are its archived
    ///   rows), so one launch with it on would lose it for good. The engine's own load ignores
    ///   the feature too (overlay tab/067); this is the second lock. Never remove it without
    ///   the owner's decision on how long download history is kept.
    /// - `TriggerNetworkDataMigration`, from the testing config on the Mac since Chromium 159 (off
    ///   by default in Chromium): with it, each profile's network files (Cookies, the HSTS and
    ///   server property files, trust tokens, reporting) move into a `Network` folder inside the
    ///   profile, once and one way: no build moves them back. Off, they stay where every Darni
    ///   release so far reads and writes them. An engine before 159 would still find moved
    ///   files (it looks for the move's marker), so turning this on later is possible; it is a
    ///   change to every profile's layout and wants its own decision and upgrade check first.
    /// - `AimEnabled` and `AimUrlNavigationFetchEnabled`, both on by default in Chromium 156:
    ///   with the first, Chromium asks Google whether the person may use Google's AI Mode
    ///   (`https://www.google.com/async/folae`, traffic annotation `aim_eligibility_fetch`)
    ///   at every profile start and on every change of the signed-in Google accounts, when the
    ///   default search engine is Google, and sends the person's google.com cookies with it.
    ///   The second asks again on a visit to an AI Mode address. Darni ships no AI and nothing
    ///   in it reads the answer (security, 2026-11-30: a browser policy does not stop the
    ///   request, the features do). Off, the service returns before it watches anything or
    ///   asks, and no navigation throttle is added. The answer an earlier build stored in a
    ///   profile (`aim_eligibility_service.aim_eligibility_response`) stays and is never read;
    ///   an older build asks again, as it always did.
    /// - `TopChromeWebUISharedRenderer` (security DM-01, security/FINDING-DM-01-dark-mode-webui-profile.md),
    ///   from the testing config since Chromium 159 (off by
    ///   default in Chromium): with it, Chromium's own window WebUIs (the WebUI toolbar, the
    ///   omnibox popup, the default-browser dialog) live in a separate in-memory profile whose
    ///   preferences lack the website dark mode one, and overlay tab/105 reads that preference
    ///   from the page's own profile on every navigation commit: in such a page the engine stops
    ///   on a CHECK (seen in the 159 engine run headless, 2026-12-01). Off, those WebUIs use the
    ///   person's profile, as on 156. The profile is in memory only, so nothing on disk changes.
    ///   tab/105's own fix comes with the next engine build; remove this then, after a check.
    /// - `OmniboxEverywhere` and `Dictation` (security NA-04), both off by default in Chromium
    ///   and turned on for Mac by the testing config Darni applies, since Chromium 159. With the
    ///   first, the engine makes an Omnibox Everywhere controller at start
    ///   (`global_features.cc`) that can register a system-wide hotkey; with the second, Chrome's
    ///   own dictation, a global hotkey and speech recognition (and Darni ships no AI). Darni
    ///   uses neither. Off, neither is created; nothing on disk changes.
    /// - Security's review of every Mac feature in the testing config at 159.0.8154.56
    ///   (NA-04, security/NA-04-testing-config-review-159.0.8154.56.md, the list from
    ///   engine/scripts/list_testing_config_features.py), off for the same reason, none of them
    ///   used by Darni: `RemoteActorCredentialSharing` and `RemoteActorCredentialSharingSearch`
    ///   (password sharing with a remote actor), `ContextHub`, `AutofillAmbientAutofill`,
    ///   `MainNodeAnnotations` (accessibility annotations from a server), `ScheduledRestart` (the
    ///   browser restarting itself on a schedule) and `GlicHotkeyLocalScope` (Gemini's hotkey).
    ///   Off, none of them starts; nothing on disk changes.
    /// - `TransientKeepAlivePolicy` (off by default in Chromium, on in the testing config Darni
    ///   applies). With it the engine keeps every renderer for 23 seconds after its last page
    ///   went, with all of its memory, so that a page of the same site opened in that time starts
    ///   faster; up to 10 at once. Closing heavy tabs then freed nothing for half a minute, and
    ///   the Task Manager showed their memory in Darni's own figure (owner, 2026-12-03; the
    ///   figures are in docs/releases/next/task-manager-closed-tabs.md). Off, a closed tab's
    ///   process ends at once, as in Chrome without the study, unless something of the site
    ///   still runs in it (a service worker, a shared worker). Nothing on disk changes.
    /// - `ApiTabsSplitView` (on by default in Chromium 159): the extension API for Chrome's own
    ///   split tabs, `chrome.tabs.createSplit` and `chrome.tabs.unsplit`, and `splitWithTabId`
    ///   in `chrome.tabs.create`. Darni does not use Chrome's split tabs: each pane of a Darni
    ///   split is a normal engine tab and the shell lays the panes out, so those calls fail
    ///   today only because a bridge tab has no tab strip. Off, the two functions are not in
    ///   the API at all and the create branch is not reached, so nothing but the bridge no
    ///   longer stands between an extension and Chrome's splits, and an engine bump cannot
    ///   turn them on unnoticed (security, PRE-splits-in-tab-groups, 2026-12-03). An extension
    ///   can't see, make or end a Darni split. Nothing on disk changes.
    /// - Security's rulings at the move to Chromium 160 (security/RULING-BUMP-160-first-inputs.md,
    ///   2026-12-13; the inputs are docs/engine/BUMP-160-SECURITY-INPUTS.md). Each is off by
    ///   default in Chromium and turned on for the Mac by 160's testing config, unless it says
    ///   otherwise. Off, none of them starts; nothing on disk changes.
    ///   - Process lifetime: `KeepAliveBrowserProcessAlive` (the browser process kept after the
    ///     last window for a page's keepalive requests; the class of `TransientKeepAlivePolicy`)
    ///     and `KeepNtpRendererAlive` (the renderer of Chrome's new tab page kept per profile).
    ///   - `HashPrefixRealTimeLookupsOnIncognitoAndGuest`: Safe Browsing's real-time lookups for
    ///     off-the-record profiles too, which in Darni are private windows and container spaces.
    ///     An off-the-record session contacts no Google service it did not already (security's
    ///     call of privacy over protection, for those sessions only); the Safe Browsing lists
    ///     kept on the Mac go on protecting them.
    ///   - `TopChromeWebUIPrerendering`: a toolbar of Chrome's own window built ahead of time for
    ///     each profile (the class of `TopChromeWebUISharedRenderer` above, security DM-01).
    ///   - `Prewarm` (on by default in Chromium, at 159 too) and its two new triggers,
    ///     `PrewarmPageLoadAndTabSwitchAfterPaintTrigger` and
    ///     `SearchEnginePrewarmDictionaryOnPreconnect`: the search engine's page, and its
    ///     compression dictionary, loaded in the background with the profile's cookies before the
    ///     person asks. Darni's own suggestions are asked without cookies; this would undo that.
    ///     `Prewarm` may come off this list only if the egress audit of a build shows it makes no
    ///     request.
    ///   - `AutofillOnTypingIgnoresAutocompleteOff`: autofill suggestions in a field the site
    ///     marked `autocomplete=off` (one-time codes, card codes). Darni keeps 159's behaviour.
    ///   - `AutofillShowGmailOtpSuggestions` and `AutofillOtpCoordinator`: one-time codes read from
    ///     Gmail, a Google-account data path. `SiteTokenProviderEnabled`: a component that mints
    ///     OAuth tokens for sites. Darni has no Google sign-in; the off list is the guard, not that.
    ///   - `PrivateInsightsFeature` (on by default on the Mac at 160; off by default at 159, where
    ///     the testing config turned it on, so it ran in Darni from the first 159 build),
    ///     `PrivateInsightsUploadTaskPipeline` and `PrivateInsightsStorageAccess`: a service that
    ///     uploads on a ten-minute timer.
    /// - `AutofillServerCommunication` (on by default in Chromium; security EG-02, ruled
    ///   2026-12-13 in security/RC-2026.1214-160-nightly.md, for the nightly after that RC). With it,
    ///   Chromium's Autofill asks Google for field predictions for every form a page shows: a
    ///   request to `https://content-autofill.googleapis.com` with the form's signature (hashes
    ///   of its field names and structure) and the build's API key, traffic annotation
    ///   `autofill_query`; after a form is submitted it can upload what it learnt
    ///   (`autofill_upload`). Google saw, from each Mac's address, which forms that Mac met, page
    ///   after page, though not the page's address. Darni has no Google account and never told
    ///   the person so; every release before this entry did it (seen headless with main's lists
    ///   of 2026-12-13: five queries in 25 s for one page with two forms). The
    ///   one feature gates both requests (`AutofillCrowdsourcingManager::IsEnabled`); no other
    ///   switch or preference is needed. Off, Autofill fills from what is on the Mac, as before:
    ///   saved addresses and cards, and field types found by Chromium's own local rules and the
    ///   page's `autocomplete` attributes, which is all it ever had in the self-test (its
    ///   launches resolve no outside name). A field only Google's server could name is no longer
    ///   recognised. Nothing on disk changes; an older build asks again.
    ///   Checks: `scripts/check-autofill-server-egress.py` (headless) and
    ///   `engine/tests/run_c_abi.py autofill_local` (the bridge's own tabs, with the fill).
    /// - `PreconnectToSearch` (on by default in Chromium, and named by the testing config's
    ///   `PreconnectToSearchDesktop` study, which only sets its two parameters; security EG-04,
    ///   ruled 2026-12-14 in security/PRE-drm-widevine.md, for the next nightly). With it,
    ///   Chromium's `SearchEnginePreconnector` opens a connection to the default search engine's
    ///   origin (`https://www.google.com` on a new profile) about 5 s after a profile starts,
    ///   and again whenever that connection closes while the browser is in use: a TLS or QUIC
    ///   connection with credentials allowed and no HTTP request, traffic annotation
    ///   `search_engine_preconnect`. It tells the chosen search engine, from the Mac's address,
    ///   when the browser started and that it is in use, before the person searches: the class
    ///   of `Prewarm` above. Seen in the engine run as headless Chromium with main's lists of
    ///   2026-12-14 (one preconnect job 4.9 s after the start). Not seen from one of Darni's own
    ///   tabs: the preconnector waits for a visible tab, hears of one only from a helper of
    ///   Chrome's own tabs, and a bridge tab has no such helper (17 s off screen with the feature
    ///   left on: no job). Whether a shipped build ever made the connection depends on whether
    ///   a tab of Chrome's own kind was ever visible in it, which was not established; the entry
    ///   relies on neither answer. The one feature gates it:
    ///   `SearchEnginePreconnector::PreconnectDSE` returns before it reads anything. Off, the
    ///   first connection to the search engine is the one a search makes. Nothing on disk
    ///   changes. Check: `scripts/check-search-preconnect-egress.py` (headless, with a control
    ///   that leaves the feature on).
    /// - `DeviceBoundSessionsDsePrewarmer` (off by default in Chromium on the Mac, turned on for
    ///   the Mac by 160's testing config; security EG-04's second lock, ruled 2026-12-14 in
    ///   security/MERGE-490cba630..567ef9bc9-eg-04-search-preconnect.md). It rides on the
    ///   preconnector above: with each preconnect it asks the network service to refresh the
    ///   device-bound sessions registered for the search engine's site, a request to that site
    ///   before the person goes there, when such a session exists. In its default mode it is made
    ///   only after the `PreconnectToSearch` gate, so that entry already stops it; its "sticky"
    ///   mode (a parameter the testing config does not set today) starts before that gate and
    ///   does not ask the feature. Off, no prewarmer is made in any mode
    ///   (`MaybeCreateDeviceBoundSessionPrewarmer` returns first). By reading: nothing was run
    ///   with a device-bound session. Nothing on disk changes.
    /// - The engine's AI features, `noAIEngineFeatureNames` (security NA-01).
    static let disabledEngineFeatureNames: [String] = ["SafeBrowsingLocalListsUseSBv5", "LazyBrowserInterfaceBroker", "PreemptiveSodaDownload",
                                                       "RemoveOldDownloadsFromHistory", "TriggerNetworkDataMigration",
                                                       "TopChromeWebUISharedRenderer", "OmniboxEverywhere", "Dictation",
                                                       "RemoteActorCredentialSharing", "RemoteActorCredentialSharingSearch",
                                                       "ContextHub", "AutofillAmbientAutofill", "MainNodeAnnotations",
                                                       "ScheduledRestart", "GlicHotkeyLocalScope", "TransientKeepAlivePolicy",
                                                       "ApiTabsSplitView",
                                                       "KeepAliveBrowserProcessAlive", "KeepNtpRendererAlive",
                                                       "HashPrefixRealTimeLookupsOnIncognitoAndGuest", "TopChromeWebUIPrerendering",
                                                       "Prewarm", "PrewarmPageLoadAndTabSwitchAfterPaintTrigger",
                                                       "SearchEnginePrewarmDictionaryOnPreconnect",
                                                       "AutofillOnTypingIgnoresAutocompleteOff",
                                                       "AutofillShowGmailOtpSuggestions", "AutofillOtpCoordinator",
                                                       "SiteTokenProviderEnabled",
                                                       "PrivateInsightsFeature", "PrivateInsightsUploadTaskPipeline",
                                                       "PrivateInsightsStorageAccess",
                                                       "AutofillServerCommunication",
                                                       "PreconnectToSearch", "DeviceBoundSessionsDsePrewarmer"]
        + noAIEngineFeatureNames
    /// Darni ships no AI, so every launch, shipped or not, turns off the engine's AI features:
    /// the list and the ruling are security's, `security/NA-01-no-ai-engine-features.md`
    /// (the 159.0.8154.34 tree read 2026-12-01). In short:
    /// - the built-in AI web APIs (Prompt, Summarizer, Writer, Rewriter, Proofreader, Embeddings,
    ///   Translator, Language Detector). Translator would make the engine download its models at
    ///   a page's request, whatever the on-device AI setting;
    /// - model execution, its logging and the on-device model's metrics; the passage embedder,
    ///   page classification and annotated page content. (`OnDeviceModelBackgroundDownload` was
    ///   here until Chromium 160, which removed the feature and the proactive download it gated;
    ///   `check-no-ai-components` shows on each build that no on-device model is registered.)
    /// - the omnibox's on-device providers (Darni doesn't use Chromium's omnibox) and the
    ///   permission prediction models;
    /// - Gemini in Chrome (`Glic*`, `PdfGlicSummarize`), Compose ("Help me write": its switch is
    ///   `ComposeEligible` since Chromium 160, which removed `Compose`), contextual tasks and
    ///   cueing, Indigo, Lens, the New Tab page's composebox and wallpaper search;
    /// - AI Mode: `AimEnabled` and `AimUrlNavigationFetchEnabled` above, and its server
    ///   eligibility requests and third-party entry point;
    /// - Safe Browsing's scam detection by a server model and by image embeddings. Darni's Safe
    ///   Browsing is the downloaded lists, which this leaves as they are.
    /// - On-device Web Speech recognition (`OnDeviceWebSpeech`, `OnDeviceWebSpeechGeminiNano`: a
    ///   model downloaded to recognise speech for the page, Gemini Nano among them; security's
    ///   NA-04 review, 12-02).
    /// - The private extension APIs of Gemini in Chrome and contextual tasks (`ApiGlicPrivate`,
    ///   `ApiContextualTasksPrivate`, `ApiContextualTasksPrivateAba`). Each one, on, makes the
    ///   engine load a component extension into every profile by itself, with `Glic` and
    ///   `ContextualTasks` off: "Gemini in Chrome" (`ApiGlicPrivate`, on by default) and
    ///   "Contextual Tasks" (`ApiContextualTasksPrivate`, on in the testing config), each a
    ///   running background process the Task Manager listed (security NA-01 addendum, 12-05).
    ///   `check_disabled_features_exist.py` fails a pin whose tree has another such feature.
    /// - Settings' "AI in Chrome" page, which those leave in place: `SkillsEnabled` (on by default
    ///   on the Mac, and in the testing config: the page's "Skills in Chromium", Gemini prompts
    ///   saved to the Google Account, and `chrome://skills`) and `GoogleSearchAiModeWorkspace`
    ///   (on by default: its "Google Search AI Mode and connected apps" link). Off, the page, its
    ///   menu entry and `chrome://skills` are gone (security NA-01 addendum, 12-05).
    /// - `ContextualTasksRearchitecture` (on in the testing config): with it and
    ///   `ApiContextualTasksPrivate` on, every https request to a Google domain (Search, YouTube,
    ///   gstatic, doubleclick…) carried `Chrome-Search-Capabilities-Version: 1.1`, telling Google
    ///   the browser can host its contextual-tasks AI panel (NA-01 addendum, 12-05).
    /// - `ContextualTasksSidePanel` (on by platform on the Mac): with `ContextualTasks` off it sent
    ///   `chrome://contextual-tasks` to Google's AI Mode (`google.com/search?udm=50`), a Google
    ///   request nobody asked for. Off, the page is an error page and makes no request (seen
    ///   headless on 159.0.8154.59; security NA-01, 12-05 next-nightly review). The shell refuses
    ///   the host as well (`NavigationURLPolicy.refusedAIWebUIHosts`).
    /// - From the move to Chromium 160 (security/RULING-BUMP-160-first-inputs.md, 2026-12-13):
    ///   `DevToolsUseGcaApi` (on in 160's testing config: DevTools' AI assistance through
    ///   Gemini Code Assist) and `AutofillAiWalletPrivatePasses` (Autofill AI's Google Wallet
    ///   passes). The second has a default by country since 160: "off in the countries Wallet does
    ///   not serve", and Darni has no variations seed, so no country, so it was on.
    ///   `engine/scripts/list_country_features.py` prints every feature of that kind and its
    ///   state with no country known; security rules on each at a pin.
    /// Several of these are on in the testing config Darni applies; `--disable-features` wins
    /// over it. `OptimizationHints` stays on: off, it takes the optimization guide's model
    /// services away, the client-side phishing model's plumbing among them. Nothing here writes
    /// to a profile, and an older build turns them back on as before. A name the tree doesn't
    /// define is ignored by Chromium without a word, so `engine/scripts/check_disabled_features_exist.py`
    /// checks every name against the pinned tree (at every pin, and in release.sh).
    static let noAIEngineFeatureNames: [String] = [
        "AIPromptAPI", "AIPromptAPIMultimodalInput", "AISummarizationAPI", "AIWriterAPI", "AIRewriterAPI",
        "AIProofreadingAPI", "AIEmbeddingsAPI", "TranslationAPI", "LanguageDetectionAPI",
        "OptimizationGuideModelExecution", "ModelQualityLogging",
        "LogOnDeviceMetricsOnStartup", "PrivateAi", "PassageEmbedder", "OnDeviceCategoryClassifier",
        "AnnotatedPageContentExtraction", "OmniboxOnDeviceTailModel",
        "OmniboxOnDeviceHeadProviderNonIncognito", "OmniboxOnDeviceHeadProviderIncognito",
        "PermissionOnDeviceGeolocationPredictions", "PermissionOnDeviceNotificationPredictions", "PermissionsAIv4",
        "Glic", "GlicActor", "GlicActorUi", "ComposeEligible", "ContextualTasks", "ContextualTasksContext", "ContextualCueingV2",
        "Indigo", "IndigoComponent", "LensOverlay",
        "AimEnabled", "AimUrlNavigationFetchEnabled", "AimServerEligibilityEnabled",
        "AimServerRequestOnStartupEnabled", "AimServerRequestOnIdentityChangeEnabled", "Aim3pEntrypoint",
        "NtpComposebox", "CustomizeChromeWallpaperSearchButton", "NtpWallpaperSearchButton", "PdfGlicSummarize",
        "ClientSideDetectionServerModelForScamDetectionDesktop", "ClientSideDetectionImageEmbeddingMatch",
        "OnDeviceWebSpeech", "OnDeviceWebSpeechGeminiNano",
        "ApiGlicPrivate", "ApiContextualTasksPrivate", "ApiContextualTasksPrivateAba",
        "SkillsEnabled", "GoogleSearchAiModeWorkspace", "ContextualTasksRearchitecture",
        "ContextualTasksSidePanel",
        "DevToolsUseGcaApi", "AutofillAiWalletPrivatePasses",
    ]
    /// What a shipped bundle passes: `disabledEngineFeatures(isShipped: true)`.
    static let disabledEngineFeatures = disabledEngineFeatures(isShipped: true)
    /// Engine features only a bundle that is not shipped turns off (development bundles, and the
    /// bundle `scripts/release.sh` is verifying).
    /// - `KeychainKeyProviderUserDataDirProtection` (Chromium 158 and later, on by default):
    ///   on any data folder but the engine's own default, Chromium gives the Safe Storage key
    ///   "v10" a blank stand-in and encrypts under a new key, "v11". The shipped app always
    ///   runs on the default folder (`engineDefaultUserDataDir`), so it keeps the protection and
    ///   the key it always had. A verification or development launch runs on a throwaway folder
    ///   (`REARC_DATA_DIR`, the self-test's): with the protection on, it could not read what the
    ///   previous release stored there, and the previous release could not read what it stores
    ///   ("v11"), so the upgrade checks would fail on data the shipped app reads. Off, such a
    ///   launch uses "v10" as every build before did. Nothing an older build reads changes.
    static let unshippedDisabledEngineFeatureNames = ["KeychainKeyProviderUserDataDirProtection"]
    static func disabledEngineFeatureNames(isShipped: Bool) -> [String] {
        disabledEngineFeatureNames + (isShipped ? [] : unshippedDisabledEngineFeatureNames)
    }
    static func disabledEngineFeatures(isShipped: Bool) -> String {
        "--disable-features=" + disabledEngineFeatureNames(isShipped: isShipped).joined(separator: ",")
    }

    enum KeychainMode: Equatable {
        /// The macOS Keychain ("Chromium Safe Storage"); the only production mode.
        case system
        /// Development bundle opted in to Chromium's mock keychain.
        case devMock
        /// The bundle requested the mock keychain but this is a release build.
        case devMockRefused
        /// A verify copy: always the mock keychain, in release builds too. It never reads the
        /// person's Safe Storage item.
        case verifyMock
        /// The verify identifier on a bundle whose signed Info.plist is not in release
        /// verification mode. `verify-bundle.sh` never makes one. It gets neither keychain:
        /// not the mock (it may be a bundle someone can distribute), and not the real one (macOS
        /// would ask the person for their item). The launch is refused.
        case verifyRefused

        /// Chromium runs with `--use-mock-keychain`.
        var usesMockKeychain: Bool { self == .devMock || self == .verifyMock }
    }

    static var isDebugBuild: Bool {
        #if DEBUG
        return true
        #else
        return false
        #endif
    }

    /// The bundle identifier decides first: a verify copy is on the mock keychain whatever
    /// else its Info.plist says, and no other identifier gets it in a release build. Both
    /// marks are needed: the identifier and `ReArcReleaseVerification` in the signed Info.plist,
    /// the key the release gates refuse in anything that ships. The identifier alone is refused.
    static func keychainMode(infoDictionary: [String: Any]?, isDebugBuild: Bool,
                             bundleIdentifier: String? = Bundle.main.bundleIdentifier) -> KeychainMode {
        if BundleIdentity.isVerifyCopy(bundleIdentifier: bundleIdentifier) {
            return VerifyCopyData.isInVerificationMode(infoDictionary: infoDictionary) ? .verifyMock : .verifyRefused
        }
        guard infoDictionary?[devMockKeychainInfoKey] as? Bool == true else { return .system }
        return isDebugBuild ? .devMock : .devMockRefused
    }

    static func browserArguments(
        _ arguments: [String],
        defaultUserDataDir: () -> String,
        keychain: KeychainMode,
        isRelease: Bool = ShippedBuild.isRelease(infoDictionary: Bundle.main.infoDictionary),
        isShipped: Bool = ShippedBuild.current
    ) -> [String] {
        var result = isRelease ? releaseArguments(arguments, allowsUserDataDir: !isShipped) : arguments
        if !result.contains(where: { $0.hasPrefix(userDataDirFlag) }) {
            result.append(userDataDirFlag + defaultUserDataDir())
        }
        if keychain.usesMockKeychain {
            if !result.contains(mockKeychainSwitch) { result.append(mockKeychainSwitch) }
        } else if isRelease {
            // Release argv is filtered above, so the switch cannot arrive that way; this says
            // it outright: a release bundle that is no verify copy never has it.
            result.removeAll { $0 == mockKeychainSwitch }
        }
        return result
    }

    /// Variables Chromium reads from the environment that a release build never takes:
    /// a TLS key log (every session key written to a file), and Google API key and OAuth
    /// client overrides, which an unbranded build lets replace the built-in key (a bad
    /// one breaks Safe Browsing while Settings still says on). Development builds keep them.
    static let releaseClearedEnvironment = ["SSLKEYLOGFILE", "GOOGLE_API_KEY", "GOOGLE_DEFAULT_CLIENT_ID", "GOOGLE_DEFAULT_CLIENT_SECRET"]

    static func environmentToClear(isRelease: Bool) -> [String] {
        isRelease ? releaseClearedEnvironment : []
    }

    /// Switches every launch carries, release and development, whatever argv said.
    /// - `--disable-stack-profiler`: Chromium runs its stack sampling profiler in every build
    ///   without Chrome's branding, as if it were a developer's (Chrome itself samples 0.006 % of
    ///   its stable users). It stops the main, graphics and network threads ten times a second for
    ///   the first 30 seconds of each start, then again for 30 seconds in every 25 minutes, and
    ///   collects reports Darni sends to nobody: about 60 of the 65 wakeups a second of an engine
    ///   showing one still page. Off here, no process is sampled: the browser decides for all.
    ///   `scripts/check-stack-profiler.py` checks it on the engine at every pin.
    static let everyLaunchSwitches = ["--disable-stack-profiler"]

    /// What every launch hands the engine: `browserArguments`, the switches every launch carries
    /// (`everyLaunchSwitches`), then the features ReArc turns on,
    /// those each profile needs among them (`enabledEngineFeatures`), and the ones ReArc turns off
    /// (`disabledEngineFeatures(isShipped:)`),
    /// in release and development builds alike. Chromium keeps only the last `--enable-features`
    /// and the last `--disable-features`, so these come after anything argv carried.
    static func engineArguments(
        _ arguments: [String],
        defaultUserDataDir: () -> String,
        keychain: KeychainMode,
        isRelease: Bool = ShippedBuild.isRelease(infoDictionary: Bundle.main.infoDictionary),
        isShipped: Bool = ShippedBuild.current
    ) -> [String] {
        browserArguments(arguments, defaultUserDataDir: defaultUserDataDir, keychain: keychain, isRelease: isRelease, isShipped: isShipped)
            + everyLaunchSwitches + [enabledEngineFeatures, disabledEngineFeatures(isShipped: isShipped)]
    }

    /// The Info.plist key Chromium reads for the folder, inside Application Support, that is
    /// its default user data folder (`chrome_paths_mac.mm`, read from the outer app bundle:
    /// this app, for the browser process and for every helper). `scripts/bundle-chromium.sh`
    /// writes `productDirName` there, which makes Darni's own engine folder,
    /// `ShellDataLocation.defaultRoot`/Chromium, that default.
    static let productDirNameInfoKey = "CrProductDirName"
    static let productDirName = "ReArc/Chromium"

    /// Chromium's default user data folder for this bundle, or nil when the bundle does not
    /// name one (Chromium's would then be real Chromium's folder, which Darni never opens).
    static func engineDefaultUserDataDir(
        infoDictionary: [String: Any]?,
        applicationSupport: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    ) -> URL? {
        guard let name = infoDictionary?[productDirNameInfoKey] as? String, !name.isEmpty else { return nil }
        return applicationSupport.appendingPathComponent(name, isDirectory: true)
    }

    /// The argv `ReArcEngineRun` gets: `arguments` without `--user-data-dir` when that folder is
    /// the engine's own default.
    ///
    /// Since Chromium 158 the engine keeps its Safe Storage key ("v10": cookies, saved
    /// passwords) only for its default data folder, and it decides "default" by comparing two
    /// paths. One named by `--user-data-dir` is first resolved through symbolic links, the
    /// default is not, so a home or data folder reached through a link would compare unequal and
    /// the person would be signed out everywhere. With no switch the engine takes the default
    /// itself, and the two are the same path by construction. The shell keeps `arguments`, with
    /// the switch, for everything it derives from the folder.
    static func argumentsForEngine(_ arguments: [String], engineDefaultUserDataDir: URL?) -> [String] {
        guard let engineDefaultUserDataDir, let dir = userDataDir(in: arguments),
              URL(fileURLWithPath: dir, isDirectory: true).standardizedFileURL.path == engineDefaultUserDataDir.standardizedFileURL.path
        else { return arguments }
        // Every occurrence: Chromium takes the last, and an earlier one must not become it.
        return arguments.filter { !$0.hasPrefix(userDataDirFlag) }
    }

    /// One line for the launch log about the argv `ReArcEngineRun` gets: the two feature
    /// switches in full, every other switch by name only (a value can be a folder or an
    /// address), and whether a data folder is named. It is how a log shows that a shipped
    /// bundle does not turn `KeychainKeyProviderUserDataDirProtection` off and runs on the
    /// engine's default folder.
    static func launchLogLine(engineArguments: [String]) -> String {
        let switches = engineArguments.dropFirst().filter { $0.hasPrefix("--") }
        func full(_ prefix: String) -> String { switches.last { $0.hasPrefix(prefix) } ?? prefix + "(none)" }
        let names = switches.filter { !$0.hasPrefix("--enable-features=") && !$0.hasPrefix("--disable-features=") }
            .map { String($0.prefix { $0 != "=" }) }
        let folder = switches.contains { $0.hasPrefix(userDataDirFlag) } ? "named by --user-data-dir" : "the engine's default (not named)"
        return "engine launch: data folder \(folder); \(full("--enable-features=")); \(full("--disable-features=")); "
            + "other switches: \(names.isEmpty ? "none" : names.joined(separator: " "))"
    }

    /// LaunchServices arguments are untrusted in shipping bundles. Only profile
    /// selection crosses this boundary; feature switches and test fixtures are
    /// appended by shell code after filtering, never accepted from argv.
    ///
    /// `allowsUserDataDir`: false in a shipped bundle (RC-0.1.0-602 T-04): the
    /// engine profile folder is always ReArc's own, so no process can start
    /// ReArc, and its Full Disk Access, on a profile it prepared. Only a bundle
    /// `scripts/release.sh` is still verifying takes one, for its throwaway
    /// profiles. A profile directory is one plain folder name inside it.
    static func releaseArguments(_ arguments: [String], allowsUserDataDir: Bool = true) -> [String] {
        var result = Array(arguments.prefix(1))
        let prefixes = allowsUserDataDir ? [userDataDirFlag, profileDirectoryFlag] : [profileDirectoryFlag]
        func accepts(_ prefix: String, _ value: String) -> Bool {
            prefix != profileDirectoryFlag || isPlainProfileDirectory(value)
        }
        var index = 1
        while index < arguments.count {
            let argument = arguments[index]
            for prefix in prefixes {
                if argument.hasPrefix(prefix), argument.count > prefix.count {
                    if accepts(prefix, String(argument.dropFirst(prefix.count))) { result.append(argument) }
                } else if argument == String(prefix.dropLast()), index + 1 < arguments.count,
                          !arguments[index + 1].isEmpty, !arguments[index + 1].hasPrefix("-") {
                    index += 1
                    if accepts(prefix, arguments[index]) { result.append(prefix + arguments[index]) }
                    break
                }
            }
            index += 1
        }
        return result
    }

    /// `Default`, `Profile 3` or a container's folder: never a path out of the user data dir.
    static func isPlainProfileDirectory(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\\") && !name.contains("\0")
            && !name.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    /// Self-test only, never the product: Chromium hides the pages of occluded
    /// windows and backgrounds their renderers (lower process priority, timer
    /// throttling). A run launched from a terminal leaves the app inactive with
    /// its windows occluded or the screen locked; under machine load a
    /// backgrounded renderer then answered trivial evaluations in about 2 s
    /// instead of under 10 ms, and the 3 s evaluation deadline failed
    /// intermittently. These switches keep self-test pages foreground.
    static let selfTestForegroundSwitches = [
        "--disable-backgrounding-occluded-windows",
        "--disable-renderer-backgrounding",
        "--disable-background-timer-throttling",
    ]

    /// Self-test only: Chromium's manual Safe Browsing hash blocklist names
    /// the fixture's inert download (65536 bytes of "a"), so it arrives as
    /// dangerous content for Keep and Discard (engine/tests/run_c_abi.py
    /// "danger"). Nothing opens or runs the file.
    static let selfTestDangerousDownloadSize = 65536
    static let selfTestDangerousDownloadSHA256 = "bf718b6f653bebc184e1479f1935b8da974d701b893afcf49e701f3e2f9f9c5a"
    static var selfTestDangerSwitch: String {
        "--safebrowsing-manual-download-blacklist=" + selfTestDangerousDownloadSHA256
    }

    /// Self-test only: the PiP fixture's video plays with sound without a user
    /// gesture (synthesized clicks cannot activate a page while the app is inactive).
    static let selfTestAutoplaySwitch = "--autoplay-policy=no-user-gesture-required"

    /// Self-test only (engine/tests NO_OUTSIDE_NETWORK, wave 18f): no
    /// background services, and every non-loopback name fails to resolve, so
    /// the run reaches no outside service (Google or otherwise). The leak
    /// check is also turned off by the test before any sign-in.
    ///
    /// Three names resolve, to the loopback address: the tracker's and the ad
    /// server's of the blocking fixture (`SelfTestBlockingFixture`), which
    /// the built-in lists block, and the site under a private suffix that the
    /// fixture's page is also loaded from. Chromium takes the first rule that matches,
    /// so they go before the rule for every other name. So do the two hosts of
    /// the closed-tab step's pages (`SelfTestClosedTabFixture`): names under
    /// `.localhost`, which "EXCLUDE localhost" does not cover. And so does
    /// `selfTestSiteKeyHost`, for the same reason.
    static let selfTestNoOutsideNetworkSwitches = [
        "--disable-background-networking",
        "--disable-component-update",
        "--host-resolver-rules=\(SelfTestBlockingFixture.resolverRules), \(SelfTestClosedTabFixture.resolverRules), "
            + "MAP \(selfTestSiteKeyHost) 127.0.0.1, MAP * ~NOTFOUND, EXCLUDE 127.0.0.1, EXCLUDE localhost",
    ]

    /// Self-test only: the `www.` name of the site `localhost`, which the dark mode step loads
    /// to see one choice darken both names of a site (`SiteKey`, step 5b). Without a rule of
    /// its own the name fails to resolve like every other, and the step's page never loads
    /// (2 of 2 runs on 2026-12-07).
    static let selfTestSiteKeyHost = "www.localhost"

    /// Self-test only: Chromium shows autofill suggestions only while the
    /// tab's view has focus in a key window; a run from a terminal often
    /// cannot make its window key (as in engine/tests autofill). It replaces the launch's own
    /// `--disable-features` (Chromium keeps the last), so it carries every feature a launch that
    /// is not shipped turns off too (a shipped bundle runs no self-test).
    static let selfTestAutofillFocusSwitch = "--disable-features="
        + (["RWHVMacHasFocusReturnsFalseForNonKeyWindow"] + disabledEngineFeatureNames(isShipped: false)).joined(separator: ",")

    /// Self-test only: Chromium does not freeze a page for five minutes after it was on
    /// screen or heard (its own protection times, parameters of its freezing policy). A
    /// self-test step cannot wait that long: here they are twenty seconds after it was on screen
    /// (long enough for the step "tab freezing now" to tell the person's Sleep, which does not
    /// wait, from tab sleep's rule, which does) and one second after it was heard. It replaces
    /// the launch's own `--enable-features` (Chromium keeps the last), so it carries every
    /// feature a launch turns on too. A release keeps the five minutes: no launch but the
    /// self-test's names them.
    static let selfTestVisibleProtectionSeconds: TimeInterval = 20
    static let selfTestFreezeProtection = "CPUMeasurementInFreezingPolicy:freezing_visible_protection_time/"
        + "\(Int(selfTestVisibleProtectionSeconds))s/freezing_audio_protection_time/1s"
    static let selfTestFreezeSwitch = "--enable-features="
        + (persistedProfileFeatureNames + enabledEngineFeatureNames + [selfTestFreezeProtection]).joined(separator: ",")

    /// `extensionDirs`: the self-test's local unpacked fixtures (`--load-extension`).
    static func selfTestArguments(_ arguments: [String], extensionDirs: [String] = []) -> [String] {
        var extra = selfTestForegroundSwitches + [selfTestDangerSwitch, selfTestAutoplaySwitch]
            + selfTestNoOutsideNetworkSwitches + [selfTestAutofillFocusSwitch, selfTestFreezeSwitch]
        if !extensionDirs.isEmpty { extra.append("--load-extension=" + extensionDirs.joined(separator: ",")) }
        return arguments + extra.filter { !arguments.contains($0) }
    }

    /// `--rearc-bench`: only the no-outside-network switches. Never the
    /// foreground switches (a user's pages background and throttle), never
    /// the self-test's danger, autoplay or focus switches.
    static func benchArguments(_ arguments: [String]) -> [String] {
        arguments + selfTestNoOutsideNetworkSwitches.filter { !arguments.contains($0) }
    }

    /// Secure DNS off in a fresh self-test profile: automatic DoH dials its
    /// resolver's IP literal, which resolver rules cannot map (wave 18f).
    static func prepareSelfTestUserDataDir(_ directory: URL) {
        let localState = directory.appendingPathComponent("Local State")
        guard !FileManager.default.fileExists(atPath: localState.path) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? Data(#"{"dns_over_https":{"mode":"off"}}"#.utf8).write(to: localState)
    }

    /// Chromium reads this before its own default, ~/Library/Application
    /// Support/Chromium/Crashpad, which ignores --user-data-dir
    /// (chrome_crash_reporter_client.cc).
    static let crashDumpEnvironmentKey = "BREAKPAD_DUMP_LOCATION"

    /// The engine's crash database: `Crashpad` in its user-data-dir, where
    /// Chrome keeps it, so a throwaway profile's dumps stay with it.
    static func crashDumpDirectory(userDataDir: URL) -> URL {
        userDataDir.appendingPathComponent("Crashpad", isDirectory: true)
    }

    /// The `--user-data-dir` the engine runs with (last occurrence wins, as in Chromium).
    static func userDataDir(in arguments: [String]) -> String? {
        arguments.last { $0.hasPrefix(userDataDirFlag) }.map { String($0.dropFirst(userDataDirFlag.count)) }
    }

    /// The startup profile directory: `ReArcEngineRun` adds
    /// `--profile-directory=Default` unless one was supplied.
    static func startupProfileDirectory(in arguments: [String]) -> String {
        arguments.last { $0.hasPrefix(profileDirectoryFlag) }
            .map { String($0.dropFirst(profileDirectoryFlag.count)) } ?? ChromiumProfileStorageMap.defaultDirectory
    }
}
