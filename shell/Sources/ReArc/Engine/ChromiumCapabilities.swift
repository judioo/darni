import Foundation
import SidebarModel

/// Optional engine features the shell adopts. Each feature is used only when
/// the engine reports at least the ABI minor version that introduced it and
/// advertises its name, so an older engine (the wave-11 ABI 1.0 build exports
/// no minor version at all) keeps working with the base feature set. Pure so
/// the gating is testable without Chromium.
struct ChromiumCapabilities: Equatable {
    static let navigationExtendedFeature = "navigation_extended"
    static let scriptEvaluationFeature = "script_evaluation"
    static let mediaMetadataSnapshotFeature = "media_metadata_snapshot"
    static let profilesFeature = "profiles"
    static let profileOffTheRecordFeature = "profile_off_the_record"
    static let scriptEvaluationIdentityFeature = "script_evaluation_identity"
    static let pageZoomFeature = "page_zoom"
    static let isolatedPageMessagesFeature = "isolated_page_messages"
    static let safeStorageBrandingFeature = "rearc_safe_storage_branding"
    static let osPermissionShutdownFeature = "os_permission_shutdown"
    static let shutdownPendingClosesFeature = "shutdown_pending_closes"
    static let profileDirectoryFeature = "profile_directory"
    static let extensionBulkInstallFeature = "extension_bulk_install"
    static let extensionBackgroundTabsFeature = "extension_background_tabs"
    static let webUICreditsFeature = "webui_credits"
    static let webUIDailyPagesFeature = "webui_daily_pages"
    static let historyRecordingFeature = "history_recording"
    static let passwordAutofillFeature = "password_autofill"
    static let findInPageFeature = "find_in_page"
    static let downloadsFeature = "downloads"
    static let javascriptDialogsFeature = "javascript_dialogs"
    static let fileChooserFeature = "file_chooser"
    static let permissionPromptsFeature = "permission_prompts"
    static let contextMenuFeature = "context_menu"
    static let passwordPromptsFeature = "password_prompts"
    static let historyQueryFeature = "history_query"
    static let dangerousDownloadsFeature = "dangerous_downloads"
    static let tabDiscardFeature = "tab_discard"
    static let searchAutocompleteFeature = "search_autocomplete"
    static let htmlFullscreenFeature = "html_fullscreen"
    static let printingFeature = "printing"
    static let pageDropsFeature = "page_drops"
    static let pictureInPictureFeature = "picture_in_picture"
    static let extensionTabHelpersFeature = "extension_tab_helpers"
    static let extensionInstallPromptsFeature = "extension_install_prompts"
    static let extensionActionsFeature = "extension_actions"
    static let autofillSuggestionsFeature = "autofill_suggestions"
    static let passwordLeakDetectionFeature = "password_leak_detection"
    static let extensionWindowsFeature = "extension_windows"
    static let autofillSavePromptsFeature = "autofill_save_prompts"
    static let httpAuthFeature = "http_auth"
    static let linkOpenRequestsFeature = "link_open_requests"
    static let devToolsFeature = "devtools"
    static let devToolsDockingFeature = "devtools_docking"
    static let clientCertificatesFeature = "client_certificates"
    static let keyEquivalentEventsFeature = "key_equivalent_events"
    static let pipEmbeddedFeature = "pip_embedded"
    /// tab/118: the embedded video's picture lands inside its view. Engines without it
    /// (`HostVideoOverlay` in every release build from 500 on) present black on screen,
    /// whatever the codec, while their own read-back shows the video (found on YouTube in
    /// 677): the overlay's view was flipped, so the remote layer started at its bottom edge
    /// and the picture was drawn below it. On those engines Picture in Picture uses
    /// Chromium's own floating window (tab/048) and the sidebar has no video.
    static let pipEmbeddedInViewFeature = "pip_embedded_in_view"
    /// The person's override of that rule, nil when unset: `defaults write com.rearc.browser
    /// ReArcHostsLiveVideo -bool YES` turns the shell's panel and sidebar video on for an
    /// engine without the fix (to work on it), `-bool NO` turns them off for one with it.
    static var hostsLiveVideo = UserDefaults.standard.object(forKey: "ReArcHostsLiveVideo") as? Bool
    static let perfMetricsFeature = "perf_metrics"
    static let earlyWindowFeature = "early_window"
    static let mediaCaptureFeature = "media_capture"
    static let searchEnginesFeature = "search_engines"
    static let extensionSidePanelsFeature = "extension_side_panels"
    static let downloadHistoryFeature = "download_history"
    static let downloadEventBatchesFeature = "download_event_batches"
    static let extensionTabGroupsFeature = "extension_tab_groups"
    static let pageThemeColorFeature = "page_theme_color"
    static let taskManagerFeature = "task_manager"
    static let contentBlockingFeature = "content_blocking"
    static let contentBlockingHostsFeature = "content_blocking_hosts"
    static let hostSitesFeature = "host_sites"
    static let sitePermissionsFeature = "site_permissions"
    static let webAuthnPromptsFeature = "webauthn_prompts"
    static let displayCaptureFeature = "display_capture"
    static let displayCaptureHiddenTabFeature = "display_capture_hidden_tab"
    static let tabFreezeFeature = "tab_freeze"
    static let tabFreezeNowFeature = "tab_freeze_now"
    static let websiteDarkModeFeature = "website_dark_mode"
    static let localPasskeysFeature = "local_passkeys"
    /// tab/112 (security DB-01): chrome.debugger sessions told to the host, with Stop.
    static let debuggerSessionsFeature = "debugger_sessions"
    /// tab/113: an extension's new tab gets its window's size (engine-only; listed for the log).
    static let extensionTabSizeFeature = "extension_tab_size"
    /// tab/114: tabs.move asked of the host (extension tab request kind 5).
    static let extensionTabMoveFeature = "extension_tab_move"
    /// tab/115: Turn Off on the debugger strip (`ReArcProfileDisableExtension`; nothing turns one on).
    static let extensionDisableFeature = "extension_disable"
    static let extensionTabGroupsHostFeature = "extension_tab_groups_host"
    /// tab/122: the engine asks the shell before an extension's tabs.group or tabs.ungroup
    /// changes a tab's group (`ReArcEngineSetTabGroupAskCallback`).
    static let extensionTabGroupAskFeature = "extension_tab_group_ask"
    /// tab/123: one site's cache or cookies cleared, and the page's certificate
    /// (`ReArcTabClearSiteData`, `ReArcTabGetConnectionInfo`).
    static let siteDataFeature = "site_data"
    /// tab/125: a discard that asks a page with a handler for leaving it first
    /// (`ReArcTabDiscardAskingPage`), so the automatic unload keeps its history.
    static let tabDiscardAskingFeature = "tab_discard_asking"
    static let extensionCurrentWindowIncognitoFeature = "extension_current_window_incognito"

    /// ABI minor version that introduced each adopted feature (C-ABI.md).
    static let introducedIn: [String: UInt32] = [
        navigationExtendedFeature: 5,
        scriptEvaluationFeature: 5,
        mediaMetadataSnapshotFeature: 5,
        profilesFeature: 6,
        profileOffTheRecordFeature: 6,
        scriptEvaluationIdentityFeature: 7,
        pageZoomFeature: 8,
        isolatedPageMessagesFeature: 9,
        safeStorageBrandingFeature: 10,
        osPermissionShutdownFeature: 11,
        shutdownPendingClosesFeature: 12,
        profileDirectoryFeature: 13,
        webUIDailyPagesFeature: 14,
        webUICreditsFeature: 52,
        extensionBulkInstallFeature: 53,
        extensionBackgroundTabsFeature: 55,
        historyRecordingFeature: 15,
        passwordAutofillFeature: 15,
        findInPageFeature: 16,
        downloadsFeature: 17,
        javascriptDialogsFeature: 18,
        fileChooserFeature: 19,
        permissionPromptsFeature: 20,
        contextMenuFeature: 21,
        passwordPromptsFeature: 22,
        historyQueryFeature: 23,
        dangerousDownloadsFeature: 24,
        tabDiscardFeature: 25,
        searchAutocompleteFeature: 26,
        htmlFullscreenFeature: 27,
        printingFeature: 28,
        pageDropsFeature: 29,
        pictureInPictureFeature: 30,
        extensionTabHelpersFeature: 31,
        extensionInstallPromptsFeature: 32,
        extensionActionsFeature: 33,
        autofillSuggestionsFeature: 34,
        passwordLeakDetectionFeature: 35,
        extensionWindowsFeature: 36,
        autofillSavePromptsFeature: 37,
        httpAuthFeature: 38,
        linkOpenRequestsFeature: 39,
        devToolsFeature: 40,
        devToolsDockingFeature: 54,
        clientCertificatesFeature: 41,
        keyEquivalentEventsFeature: 42,
        pipEmbeddedFeature: 43,
        perfMetricsFeature: 44,
        earlyWindowFeature: 45,
        mediaCaptureFeature: 46,
        searchEnginesFeature: 46,
        extensionSidePanelsFeature: 47,
        downloadHistoryFeature: 48,
        downloadEventBatchesFeature: 49,
        extensionTabGroupsFeature: 50,
        pageThemeColorFeature: 51,
        taskManagerFeature: 65,
        contentBlockingFeature: 66,
        sitePermissionsFeature: 67,
        webAuthnPromptsFeature: 68,
        contentBlockingHostsFeature: 69,
        hostSitesFeature: 69,
        displayCaptureFeature: 70,
        // Bridge 0.82.0 (engine patch tab/102): a behaviour of the 1.70 calls, no new minor.
        displayCaptureHiddenTabFeature: 70,
        tabFreezeFeature: 71,
        tabFreezeNowFeature: 74,
        websiteDarkModeFeature: 73,
        // Numbered 1.72 and applied to the engine after 1.73's patch: the minor says an engine
        // may have it (72 or more), and only the feature's name says it does.
        localPasskeysFeature: 72,
        debuggerSessionsFeature: 78,
        // Bridge 0.93.0 (tab/113): a behaviour of the extension tab requests, no new call.
        extensionTabSizeFeature: 78,
        extensionTabMoveFeature: 79,
        extensionDisableFeature: 80,
        extensionTabGroupsHostFeature: 81,
        extensionTabGroupAskFeature: 82,
        siteDataFeature: 83,
        tabDiscardAskingFeature: 84,
        // Bridge 0.95.0 (tab/118): where the embedded video's layer sits, no new call or minor.
        // Only the feature's name says an engine has it.
        pipEmbeddedInViewFeature: 43,
        // Bridge 0.91.0 (engine patch tab/110, first in Chromium 159): a behaviour of the 1.36
        // extension windows, no new minor. Only the feature's name says an engine has it.
        extensionCurrentWindowIncognitoFeature: 36,
    ]

    /// nil when the engine does not export `ReArcEngineABIMinorVersion`.
    var abiMinorVersion: UInt32?
    /// data:, file:, chrome://settings, chrome://version and view-source: navigation.
    var navigationExtended: Bool
    /// `ReArcTabEvaluateScript`.
    var scriptEvaluation: Bool
    /// Every media event carries an authoritative metadata snapshot.
    var mediaMetadataSnapshot: Bool
    /// Named persistent profiles (`ReArcProfileOpen` / `ReArcProfileClose`).
    var profiles: Bool
    /// `ReArcProfileCreateOffTheRecord`; requires `profiles`.
    var profileOffTheRecord: Bool
    /// `ReArcTabEvaluateScript2` and `ReArcTabGetDocumentIdentity`; requires `scriptEvaluation`.
    var scriptEvaluationIdentity: Bool
    /// Chromium page zoom (get/set factor, zoom events).
    var pageZoom: Bool
    /// `rearcPostMessage` in isolated worlds, delivered to the page-message callback.
    var isolatedPageMessages: Bool
    /// Safe Storage keychain item named "ReArc Safe Storage" (build-time branding).
    var safeStorageBranding: Bool
    /// Shutdown no longer waits on read-only macOS permission (TCC) queries. No Swift call.
    var osPermissionShutdown: Bool
    /// `ReArcEngineShutdown` joins standalone tab closes still in flight.
    var shutdownPendingCloses: Bool
    /// `ReArcProfileOpenDirectory`: open an existing profile directory in place; requires `profiles`.
    var profileDirectory: Bool
    /// Static chrome://credits licence page; requires `navigationExtended`.
    var webUICredits: Bool
    /// chrome://history, downloads, password-manager and extensions; requires `navigationExtended`.
    var webUIDailyPages: Bool
    /// Chromium's HistoryTabHelper records every non-OTR tab (chrome://history). No Swift call.
    var historyRecording: Bool
    /// ChromePasswordManagerClient fills saved credentials (save offers: `passwordPrompts`). No Swift call.
    var passwordAutofill: Bool
    /// `ReArcTabFindStart/Next/Stop` and find result events.
    var findInPage: Bool
    /// Download events, `ReArcDownloadSetPolicy` and `ReArcDownloadAction`.
    var downloads: Bool
    /// alert/confirm/prompt/beforeunload requests and `ReArcJavaScriptDialogRespond`.
    var javascriptDialogs: Bool
    /// `<input type=file>` and download save-path requests, `ReArcFileChooserRespond`.
    var fileChooser: Bool
    /// Permission requests and `ReArcPermissionRespond` (with persist).
    var permissionPrompts: Bool
    /// Page context menu events and `ReArcContextMenuCommand`.
    var contextMenu: Bool
    /// Password save/update offers and `ReArcPasswordPromptRespond`; requires `passwordAutofill`.
    var passwordPrompts: Bool
    /// `ReArcHistoryQuery` / `ReArcHistoryDeleteURL` on persistent profiles (command-bar history).
    var historyQuery: Bool
    /// `ReArcDownloadGetWarning` / `ReArcDownloadResolveDanger`; requires `downloads`.
    var dangerousDownloads: Bool
    /// `ReArcTabDiscard` and tab-event kinds 5 (discarded) / 6 (discard cleared).
    var tabDiscard: Bool
    /// `ReArcTabFreeze`, `ReArcTabUnfreeze` and `ReArcTabGetFreezeState` (ABI
    /// 1.71, engine patch `tab/103`): a hidden page is frozen before it is
    /// unloaded. Without it pages run until the unload.
    var tabFreeze: Bool
    /// `ReArcTabFreezeNow` (ABI 1.74, engine patch `tab/106`): the person's
    /// Sleep freezes a hidden page at once, without Chromium's five minutes
    /// after the tab was last on screen; requires `tabFreeze`. Without it the
    /// person's Sleep asks as the automatic one does.
    var tabFreezeNow: Bool
    /// Default search provider and input classification. The feature's autocomplete call is
    /// never used: suggestions are the shell's own (`ShellSearchSuggestions`).
    var searchAutocomplete: Bool
    /// Page fullscreen requests (`ReArcEngineSetFullscreenCallback`, `ReArcTabExitFullscreen`).
    var htmlFullscreen: Bool
    /// Print requests (`ReArcEngineSetPrintCallback`) and `ReArcTabPrintToPDF`.
    var printing: Bool
    /// Drops into pages under `ReArcEngineSetDropPolicy` (before it, drops are aborted).
    var pageDrops: Bool
    /// Video PiP (`ReArcEngineSetPictureInPictureCallback`, `ReArcTabSetPictureInPicture`).
    var pictureInPicture: Bool
    /// Extension tab helpers on registry tabs (content scripts, messaging, activeTab). No Swift call.
    var extensionTabHelpers: Bool
    /// Extension install/re-enable/permission/uninstall prompts (`ReArcEngineSetExtensionPromptCallback`).
    var extensionInstallPrompts: Bool
    /// Toolbar actions and popups (`ReArcTabGetExtensionActions`, `ReArcTabRunExtensionAction`).
    var extensionActions: Bool
    /// Host-drawn autofill suggestions (`ReArcEngineSetAutofillCallback`, `ReArcAutofillAccept`).
    var autofillSuggestions: Bool
    /// `ReArcProfileGet/SetPasswordLeakDetection`.
    var passwordLeakDetection: Bool
    /// Logical extension windows and tab requests (`ReArcTabSetExtensionWindow`, `ReArcEngineSetExtensionTabRequestCallback`).
    var extensionWindows: Bool
    /// Local card/address save offers (`ReArcEngineSetAutofillSaveCallback`).
    var autofillSavePrompts: Bool
    /// HTTP Basic/Digest sign-in requests (`ReArcEngineSetHttpAuthCallback`, `ReArcHttpAuthRespond`).
    var httpAuth: Bool
    /// ⌘/⇧⌘/⇧/⌥⌘/middle-click link opens routed to the host (`ReArcEngineSetLinkOpenCallback`);
    /// requires `extensionWindows`, whose window report the reply is checked against.
    var linkOpenRequests: Bool
    /// Registry-hosted bundled DevTools frontends (`ReArcTabOpenDevTools`).
    var devTools: Bool
    /// Dockable frontends (`ReArcEngineSetDevToolsDockCallback`): Chrome's Dock side,
    /// device toolbar and the frontend's own layout of the page; requires `devTools`.
    var devToolsDocking: Bool
    /// TLS client-certificate selection (`ReArcEngineSetClientCertificateCallback`, `ReArcClientCertificateRespond`).
    var clientCertificates: Bool
    /// The page's verdict on each Command/Control key (`ReArcEngineSetKeyEquivalentCallback`):
    /// unconsumed keys run the shell's menu shortcut instead of being dropped.
    var keyEquivalentEvents: Bool
    /// Video PiP renders into a shell view (`ReArcEngineSetVideoOverlayCallback`) and
    /// media events come with `ReArcTabGetMediaActions`; requires `pictureInPicture`.
    var pipEmbedded: Bool
    /// The engine's embedded video shows inside its view (tab/118). Without it
    /// `pipEmbedded` stays off unless `hostsLiveVideo` forces it.
    var pipEmbeddedInView: Bool
    /// Measurement channels for the bench (`ReArcEngineSetPageTimingCallback`,
    /// `ReArcEngineSetViewPresentationCallback`, `ReArcMetricsGetHistogram`,
    /// `ReArcEngineGetProcesses`). Only `--rearc-bench` registers the callbacks.
    var perfMetrics: Bool
    /// `ReArcEngineSetEarlyWindowCallback`: the shell puts up its cached window
    /// when the application exists, before browser threads and profiles (launch).
    var earlyWindow: Bool
    /// Per-tab camera/microphone/screen capture and the page's own camera and mic
    /// state (`ReArcEngineSetMediaCaptureCallback`), with `ReArcTabSetCaptureMuted`
    /// through the page's media session toggles (the call card).
    var mediaCapture: Bool
    /// The profile's default-search choices and `ReArcSearchSetDefaultEngine` (Settings).
    var searchEngines: Bool
    /// An extension allowed in Incognito is given a focused private window as its current
    /// window (`tabs.query({currentWindow})`, `windows.getCurrent`; engine tab/110). No Swift
    /// call: the shell reports its windows as before. Requires `extensionWindows` and
    /// `profileOffTheRecord`. The self-test's step for it runs only with it
    /// (`currentWindowSelfTestSkip`).
    var extensionCurrentWindowIncognito: Bool
    /// chrome.sidePanel panels as hosted tabs beside the page (`ReArcTabOpenSidePanel`,
    /// `ReArcEngineSetSidePanelCallback`); requires `extensionActions` (toolbar clicks).
    var extensionSidePanels: Bool
    /// Sliced history loads with a live-item limit, archived rows paged off the
    /// main thread (`ReArcDownloadSetHistoryPolicy`, `ReArcDownloadQueryArchived`); requires `downloads`.
    var downloadHistory: Bool
    /// Download events in batches with their items' times
    /// (`ReArcEngineSetDownloadBatchCallback`); requires `downloads`.
    var downloadEventBatches: Bool
    /// Tab groups, tab events and window focus for extensions (Claude in
    /// Chrome's anchor group); engine-only, nothing to register. Requires `extensionWindows`.
    var extensionTabGroups: Bool
    /// Theme-colour events and the top-edge snapshot for the toolbar colour
    /// (`ReArcEngineSetThemeColorCallback`, snapshot scope 2).
    var extensionBulkInstall: Bool
    /// `ReArcExtensionTabRequestRespondInBackground`: an import's new
    /// extensions open their pages unselected. Requires `extensionWindows`.
    var extensionBackgroundTabs: Bool
    /// `ReArcEngineSetDebuggerCallback`, `ReArcDebuggerStop`, `ReArcDebuggerGetSessions` (DB-01).
    var debuggerSessions: Bool
    /// The engine sizes an extension's new tab (no shell call; the log says it).
    var extensionTabSize: Bool
    /// Extension tab request kind 5 and `ReArcExtensionTabRequestGetIndex`. Requires `extensionWindows`.
    var extensionTabMove: Bool
    /// `ReArcProfileDisableExtension`, for Turn Off. Requires `debuggerSessions`.
    var extensionDisable: Bool
    /// tab/116: extensions' tab groups told to the shell, the person's edits told back. Requires `extensionWindows`.
    var extensionTabGroupsHost: Bool
    /// tab/122: the shell answers the engine's question about a tab an extension would group or
    /// ungroup (a split's pane and a pinned tab are refused at the API). Requires `extensionTabGroupsHost`.
    var extensionTabGroupAsk: Bool
    var pageThemeColor: Bool
    /// `ReArcEngineGetProcessDetails`: what the Task Manager shows besides
    /// the process list (pages and frames apart, extension and service
    /// names, the spare renderer, network bytes). Requires `perfMetrics`.
    var taskManager: Bool
    /// Built-in ad and tracker blocking: the blocklist directory, a
    /// profile's level, exceptions and own rules, and a tab's blocked count
    /// (ABI 1.66, CONTENT-BLOCKING.md §5). Without it every blocking surface
    /// is hidden.
    var contentBlocking: Bool
    /// `ReArcTabCopyBlockedHosts`: the sites behind a tab's blocked count,
    /// for the list under the site controls row (ABI 1.69). Without it the
    /// row shows the count alone.
    var contentBlockingHosts: Bool
    /// `ReArcEngineCopySiteOfHost`: the site of a host by Chromium's public
    /// suffix list (ABI 1.69). Without it the shell names a site by its own
    /// rules, which are narrower where they cannot be sure (`SiteNames`).
    var hostSites: Bool
    /// What Chromium holds for a tab's site: every setting with its state,
    /// the devices chosen for it and what the page uses now, with allow,
    /// block, reset and revoke (ABI 1.67). Without it the site panel shows
    /// the shell's own record of its prompts' answers.
    var sitePermissions: Bool
    /// The steps of a passkey or security key request, for the shell's own
    /// sheet (ABI 1.68). Without it such a request shows nothing and times out.
    var passkeyPrompts: Bool
    /// A page's request to share a tab, a window or the screen
    /// (`getDisplayMedia`), for the shell's own sheet, and the call that ends
    /// a share (ABI 1.70). Without it the request fails at once, as before.
    var screenSharing: Bool
    /// The engine can share a tab nobody looks at, and its page stays hidden
    /// to its own scripts while it is shared (bridge 0.82.0, engine patch
    /// `tab/102`). An engine with `screenSharing` and without this one fails
    /// such a share after ten seconds (a tab it never showed), or tells the
    /// shared page it is visible; the shell does not share with it at all.
    var screenSharingHiddenTabs: Bool
    /// One site's cache or its cookies cleared for a tab's page, and the
    /// page's certificate chain (ABI 1.83, engine patch `tab/123`). Without
    /// it the site controls' Clear Cache and Clear Cookies are listed off and
    /// the Secure button shows no certificate.
    var siteData: Bool
    /// `ReArcTabDiscardAskingPage` (ABI 1.84, engine patch `tab/125`): the
    /// automatic unload discards a page with a handler for leaving it after
    /// asking it, and the tab keeps its back and forward history; requires
    /// `tabDiscard`. Without it such a page is asked to close instead
    /// (`BrowserViewModel.unloadThroughItsPage`) and its history goes.
    var tabDiscardAsking: Bool
    /// Dark mode for websites: a profile's pages are dark, with the hosts
    /// that differ, read by the engine at every navigation (ABI 1.73, engine
    /// patch `tab/105`). Without it the setting and the site controls row
    /// are hidden and pages are as before.
    var websiteDarkMode: Bool
    /// The list and the delete of a profile's "this Mac" passkeys, for
    /// Settings (ABI 1.72, engine patch `tab/104`). Without it Settings has
    /// no such list; passkey requests are as before.
    var localPasskeys: Bool

    static let none = ChromiumCapabilities(abiMinorVersion: nil, hasFeature: { _ in false })

    init(abiMinorVersion: UInt32?, hasFeature: (String) -> Bool) {
        self.abiMinorVersion = abiMinorVersion
        let minor = abiMinorVersion ?? 0
        func adopted(_ feature: String) -> Bool {
            minor >= (Self.introducedIn[feature] ?? .max) && hasFeature(feature)
        }
        navigationExtended = adopted(Self.navigationExtendedFeature)
        scriptEvaluation = adopted(Self.scriptEvaluationFeature)
        mediaMetadataSnapshot = adopted(Self.mediaMetadataSnapshotFeature)
        profiles = adopted(Self.profilesFeature)
        extensionBulkInstall = profiles && adopted(Self.extensionBulkInstallFeature)
        profileOffTheRecord = profiles && adopted(Self.profileOffTheRecordFeature)
        scriptEvaluationIdentity = scriptEvaluation && adopted(Self.scriptEvaluationIdentityFeature)
        pageZoom = adopted(Self.pageZoomFeature)
        isolatedPageMessages = adopted(Self.isolatedPageMessagesFeature)
        safeStorageBranding = adopted(Self.safeStorageBrandingFeature)
        osPermissionShutdown = adopted(Self.osPermissionShutdownFeature)
        shutdownPendingCloses = adopted(Self.shutdownPendingClosesFeature)
        profileDirectory = profiles && adopted(Self.profileDirectoryFeature)
        webUICredits = navigationExtended && adopted(Self.webUICreditsFeature)
        webUIDailyPages = navigationExtended && adopted(Self.webUIDailyPagesFeature)
        historyRecording = adopted(Self.historyRecordingFeature)
        passwordAutofill = adopted(Self.passwordAutofillFeature)
        findInPage = adopted(Self.findInPageFeature)
        downloads = adopted(Self.downloadsFeature)
        javascriptDialogs = adopted(Self.javascriptDialogsFeature)
        fileChooser = adopted(Self.fileChooserFeature)
        permissionPrompts = adopted(Self.permissionPromptsFeature)
        contextMenu = adopted(Self.contextMenuFeature)
        passwordPrompts = passwordAutofill && adopted(Self.passwordPromptsFeature)
        historyQuery = adopted(Self.historyQueryFeature)
        dangerousDownloads = downloads && adopted(Self.dangerousDownloadsFeature)
        tabDiscard = adopted(Self.tabDiscardFeature)
        tabFreeze = adopted(Self.tabFreezeFeature)
        tabFreezeNow = tabFreeze && adopted(Self.tabFreezeNowFeature)
        searchAutocomplete = adopted(Self.searchAutocompleteFeature)
        htmlFullscreen = adopted(Self.htmlFullscreenFeature)
        printing = adopted(Self.printingFeature)
        pageDrops = adopted(Self.pageDropsFeature)
        pictureInPicture = adopted(Self.pictureInPictureFeature)
        extensionTabHelpers = adopted(Self.extensionTabHelpersFeature)
        extensionInstallPrompts = adopted(Self.extensionInstallPromptsFeature)
        extensionActions = adopted(Self.extensionActionsFeature)
        autofillSuggestions = adopted(Self.autofillSuggestionsFeature)
        passwordLeakDetection = adopted(Self.passwordLeakDetectionFeature)
        extensionWindows = adopted(Self.extensionWindowsFeature)
        autofillSavePrompts = adopted(Self.autofillSavePromptsFeature)
        httpAuth = adopted(Self.httpAuthFeature)
        linkOpenRequests = extensionWindows && adopted(Self.linkOpenRequestsFeature)
        devTools = adopted(Self.devToolsFeature)
        devToolsDocking = devTools && adopted(Self.devToolsDockingFeature)
        clientCertificates = adopted(Self.clientCertificatesFeature)
        keyEquivalentEvents = adopted(Self.keyEquivalentEventsFeature)
        pipEmbeddedInView = pictureInPicture && adopted(Self.pipEmbeddedFeature) && adopted(Self.pipEmbeddedInViewFeature)
        pipEmbedded = pictureInPicture && adopted(Self.pipEmbeddedFeature) && (Self.hostsLiveVideo ?? pipEmbeddedInView)
        perfMetrics = adopted(Self.perfMetricsFeature)
        earlyWindow = adopted(Self.earlyWindowFeature)
        mediaCapture = adopted(Self.mediaCaptureFeature)
        searchEngines = adopted(Self.searchEnginesFeature)
        extensionSidePanels = extensionActions && adopted(Self.extensionSidePanelsFeature)
        extensionCurrentWindowIncognito = extensionWindows && profileOffTheRecord
            && adopted(Self.extensionCurrentWindowIncognitoFeature)
        downloadHistory = downloads && adopted(Self.downloadHistoryFeature)
        downloadEventBatches = downloads && adopted(Self.downloadEventBatchesFeature)
        extensionTabGroups = extensionWindows && adopted(Self.extensionTabGroupsFeature)
        pageThemeColor = adopted(Self.pageThemeColorFeature)
        taskManager = perfMetrics && adopted(Self.taskManagerFeature)
        contentBlocking = profiles && adopted(Self.contentBlockingFeature)
        contentBlockingHosts = contentBlocking && adopted(Self.contentBlockingHostsFeature)
        hostSites = adopted(Self.hostSitesFeature)
        sitePermissions = adopted(Self.sitePermissionsFeature)
        passkeyPrompts = adopted(Self.webAuthnPromptsFeature)
        // What is shared shows from media_capture: without it there would be no bar and no Stop.
        screenSharing = mediaCapture && adopted(Self.displayCaptureFeature)
        screenSharingHiddenTabs = screenSharing && adopted(Self.displayCaptureHiddenTabFeature)
        websiteDarkMode = profiles && adopted(Self.websiteDarkModeFeature)
        localPasskeys = profiles && adopted(Self.localPasskeysFeature)
        extensionBackgroundTabs = extensionWindows && adopted(Self.extensionBackgroundTabsFeature)
        debuggerSessions = adopted(Self.debuggerSessionsFeature)
        extensionTabSize = extensionWindows && adopted(Self.extensionTabSizeFeature)
        extensionTabMove = extensionWindows && adopted(Self.extensionTabMoveFeature)
        extensionDisable = debuggerSessions && adopted(Self.extensionDisableFeature)
        extensionTabGroupsHost = extensionWindows && adopted(Self.extensionTabGroupsHostFeature)
        extensionTabGroupAsk = extensionTabGroupsHost && adopted(Self.extensionTabGroupAskFeature)
        siteData = adopted(Self.siteDataFeature)
        tabDiscardAsking = tabDiscard && adopted(Self.tabDiscardAskingFeature)
    }

    /// Inspect in the page menu: the shell opens a hosted frontend itself
    /// (ABI 1.40); before it, Inspect stays listed disabled.
    var canInspect: Bool { devTools }

    /// "Ask where to save" for downloads: download policy prompt 1 needs a host file chooser (ABI 1.19).
    var downloadSavePrompt: Bool { downloads && fileChooser }

    /// The toolbar (actions, popups) and the extensions menu; prompts are registered on their own flag.
    var extensionToolbar: Bool { extensionActions }

    /// WAVE-18-REPORT concern A gate: both browser-less helper features at 1.15.
    var browserlessHelpers: Bool { historyRecording && passwordAutofill }

    var navigationSchemes: NavigationURLPolicy.EngineSchemes {
        guard navigationExtended else { return [] }
        var schemes = NavigationURLPolicy.EngineSchemes.chromium
        if webUIDailyPages { schemes.insert(.dailyWebUI) }
        if webUICredits { schemes.insert(.creditsWebUI) }
        return schemes
    }

    /// Keychain item the engine reads its Safe Storage key from.
    var safeStorageKeychainItem: String {
        safeStorageBranding ? "ReArc Safe Storage" : "Chromium Safe Storage"
    }

    var summary: String {
        let minor = abiMinorVersion.map(String.init) ?? "absent"
        let flags: [(String, Bool)] = [
            (Self.navigationExtendedFeature, navigationExtended),
            (Self.scriptEvaluationFeature, scriptEvaluation),
            (Self.mediaMetadataSnapshotFeature, mediaMetadataSnapshot),
            (Self.profilesFeature, profiles),
            (Self.profileOffTheRecordFeature, profileOffTheRecord),
            (Self.scriptEvaluationIdentityFeature, scriptEvaluationIdentity),
            (Self.pageZoomFeature, pageZoom),
            (Self.isolatedPageMessagesFeature, isolatedPageMessages),
            (Self.safeStorageBrandingFeature, safeStorageBranding),
            (Self.osPermissionShutdownFeature, osPermissionShutdown),
            (Self.shutdownPendingClosesFeature, shutdownPendingCloses),
            (Self.profileDirectoryFeature, profileDirectory),
            (Self.webUIDailyPagesFeature, webUIDailyPages),
            (Self.webUICreditsFeature, webUICredits),
            (Self.extensionBulkInstallFeature, extensionBulkInstall),
            (Self.historyRecordingFeature, historyRecording),
            (Self.passwordAutofillFeature, passwordAutofill),
            (Self.findInPageFeature, findInPage),
            (Self.downloadsFeature, downloads),
            (Self.javascriptDialogsFeature, javascriptDialogs),
            (Self.fileChooserFeature, fileChooser),
            (Self.permissionPromptsFeature, permissionPrompts),
            (Self.contextMenuFeature, contextMenu),
            (Self.passwordPromptsFeature, passwordPrompts),
            (Self.historyQueryFeature, historyQuery),
            (Self.dangerousDownloadsFeature, dangerousDownloads),
            (Self.tabDiscardFeature, tabDiscard),
            (Self.tabFreezeFeature, tabFreeze),
            (Self.tabFreezeNowFeature, tabFreezeNow),
            (Self.searchAutocompleteFeature, searchAutocomplete),
            (Self.htmlFullscreenFeature, htmlFullscreen),
            (Self.printingFeature, printing),
            (Self.pageDropsFeature, pageDrops),
            (Self.pictureInPictureFeature, pictureInPicture),
            (Self.extensionTabHelpersFeature, extensionTabHelpers),
            (Self.extensionInstallPromptsFeature, extensionInstallPrompts),
            (Self.extensionActionsFeature, extensionActions),
            (Self.autofillSuggestionsFeature, autofillSuggestions),
            (Self.passwordLeakDetectionFeature, passwordLeakDetection),
            (Self.extensionWindowsFeature, extensionWindows),
            (Self.autofillSavePromptsFeature, autofillSavePrompts),
            (Self.httpAuthFeature, httpAuth),
            (Self.linkOpenRequestsFeature, linkOpenRequests),
            (Self.devToolsFeature, devTools),
            (Self.clientCertificatesFeature, clientCertificates),
            (Self.keyEquivalentEventsFeature, keyEquivalentEvents),
            (Self.pipEmbeddedFeature, pipEmbedded),
            (Self.pipEmbeddedInViewFeature, pipEmbeddedInView),
            (Self.perfMetricsFeature, perfMetrics),
            (Self.earlyWindowFeature, earlyWindow),
            (Self.mediaCaptureFeature, mediaCapture),
            (Self.searchEnginesFeature, searchEngines),
            (Self.extensionSidePanelsFeature, extensionSidePanels),
            (Self.extensionCurrentWindowIncognitoFeature, extensionCurrentWindowIncognito),
            (Self.downloadHistoryFeature, downloadHistory),
            (Self.downloadEventBatchesFeature, downloadEventBatches),
            (Self.extensionTabGroupsFeature, extensionTabGroups),
            (Self.taskManagerFeature, taskManager),
            (Self.contentBlockingFeature, contentBlocking),
            (Self.contentBlockingHostsFeature, contentBlockingHosts),
            (Self.hostSitesFeature, hostSites),
            (Self.sitePermissionsFeature, sitePermissions),
            (Self.webAuthnPromptsFeature, passkeyPrompts),
            (Self.displayCaptureFeature, screenSharing),
            (Self.displayCaptureHiddenTabFeature, screenSharingHiddenTabs),
            (Self.websiteDarkModeFeature, websiteDarkMode),
            (Self.localPasskeysFeature, localPasskeys),
            (Self.debuggerSessionsFeature, debuggerSessions),
            (Self.extensionTabSizeFeature, extensionTabSize),
            (Self.extensionTabMoveFeature, extensionTabMove),
            (Self.extensionDisableFeature, extensionDisable),
            (Self.extensionTabGroupsHostFeature, extensionTabGroupsHost),
            (Self.extensionTabGroupAskFeature, extensionTabGroupAsk),
            (Self.siteDataFeature, siteData),
            (Self.pageThemeColorFeature, pageThemeColor),
            (Self.devToolsDockingFeature, devToolsDocking),
            (Self.extensionBackgroundTabsFeature, extensionBackgroundTabs),
        ]
        return "ABI minor \(minor): " + flags.map { "\($0.0)=\($0.1 ? 1 : 0)" }.joined(separator: " ")
    }
}

extension ChromiumCapabilities {
    /// The self-test's step for an extension's current window in a private
    /// window (security's condition for the 159 release candidate) runs only
    /// on an engine with tab/110. On any other (156, which ships until the
    /// pin moves) it logs this line and passes: nil means run the step.
    var currentWindowSelfTestSkip: String? {
        guard !extensionCurrentWindowIncognito else { return nil }
        return "SKIP (engine without tab/110) private window as an extension's current window: the engine does not report "
            + "\(Self.extensionCurrentWindowIncognitoFeature); an extension allowed in Incognito is given the browser window there"
    }
}
