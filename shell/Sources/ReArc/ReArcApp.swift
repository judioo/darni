import SidebarModel
import SwiftUI

/// WebKit-path SwiftUI app; launched by `ReArcMain`.
struct ReArcApp: App {
    @State private var model = BrowserViewModel()
    @NSApplicationDelegateAdaptor(WebKitAppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup("Darni") {
            BrowserView(model: model)
                .onAppear {
                    // The Settings scene opens through AppKit's action (macOS 14).
                    model.presentSettings = { _ in NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil) }
                    model.appIcon.apply()
                    // The app's own model (a test's never migrates the person's settings); it does nothing twice.
                    model.migrateVideoLeaveMode()
                    if appDelegate.model == nil { model.removeUnusedProfileAvatarImages() }
                    appDelegate.model = model
                    appDelegate.startOnboardingIfNeeded()
                }
        }
        .windowStyle(.hiddenTitleBar)

        WindowGroup("Little Darni", id: "littleArc", for: LittleArcWindow.ID.self) { $windowID in
            if let windowID {
                LittleArcWindowView(model: model, windowID: windowID)
            } else {
                Text("No Little Darni window")
            }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(LittleArcWindowView.defaultSize(within: nil))

        WindowGroup("Private Window", id: "private", for: UUID.self) { $windowID in
            if let windowID, let window = model.privateWindows[windowID] {
                Group {
                    if window.opening == .page {
                        PrivateBrowserWindowView(model: model, window: window)
                    } else {
                        PrivateWindowView(model: model, window: window)
                    }
                }
                .onDisappear { model.privateWindowClosed(windowID) }
            } else {
                ClosedPrivateWindowView()
            }
        }
        // The sidebar runs up under the title bar, as in a browser window. The window is then
        // moved to the frame of the window it was opened from (`PrivateWindowPlacement.place`).
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 820)
        .commands {
            // The rest of the old ReArc menu's switches are in Settings (wave 35).
            CommandGroup(replacing: .appInfo) {
                Button("About Darni") { AboutWindowController.shared.present() }
            }
            CommandGroup(after: .appInfo) {
                ShellMenuButtons(groups: ShellMenus.finishSetup(model), overrides: model.shortcutOverrides)
                Button("Set Darni as Default Browser…") { model.setAsDefaultBrowser() }
                ShellMenuButtons(groups: ShellMenus.airTrafficControl(model), overrides: model.shortcutOverrides)
            }
            // Warn before quitting: only ⌘Q asks.
            CommandGroup(replacing: .appTermination) {
                Button("Quit Darni") {
                    let open = NSApp.windows.filter { $0.isVisible && $0.canBecomeMain && !($0 is NSPanel) }.count
                    if model.confirmQuit(browserWindows: open) { NSApp.terminate(nil) }
                }
                .keyboardShortcut("q")
            }
            // Cmd+T — new tab, replacing File > New (window).
            CommandGroup(replacing: .newItem) {
                // New Tab, Open Command Bar and Close Tab are the key window's: off under a question of Darni's.
                Button("New Tab") { if ShellMenus.keyWindowTakesCommands(model) { model.newTab() } }
                    .keyboardShortcut("t")
                    .disabled(!ShellMenus.keyWindowTakesCommands(model))
                Button("New Private Window") { model.openPrivateWindow() }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                Button("New Little Darni Window") { model.openBlankLittleArc() }
                    .keyboardShortcut("n", modifiers: [.command, .option])
                Button("Open Command Bar") { if ShellMenus.keyWindowTakesCommands(model) { model.focusLocation() } }
                    .keyboardShortcut("l")
                    .disabled(!ShellMenus.keyWindowTakesCommands(model))
                ShellMenuButtons(groups: ShellMenus.peek(model), overrides: model.shortcutOverrides)
                Divider()
                ShellMenuButtons(groups: ShellMenus.documents(model), overrides: model.shortcutOverrides)
            }
            // Arc keeps Copy URL in the Edit menu.
            CommandGroup(after: .pasteboard) {
                Divider()
                ShellMenuButtons(groups: ShellMenus.copyLink(model), overrides: model.shortcutOverrides)
            }
            // Cmd+S — toggle the sidebar, replacing File > Save.
            CommandGroup(replacing: .saveItem) {
                // The window that has the keyboard, a private window included.
                ShellMenuButtons(groups: ShellMenus.sidebar(model), overrides: model.shortcutOverrides)
            }
            CommandGroup(replacing: .importExport) {
                ShellMenuButtons(groups: ShellMenus.importing(model, chromiumImporter: false), overrides: model.shortcutOverrides)
            }
            CommandGroup(replacing: .printItem) {
                ShellMenuButtons(groups: ShellMenus.capture(model), overrides: model.shortcutOverrides)
                Divider()
                ShellMenuButtons(groups: ShellMenus.printing(model), overrides: model.shortcutOverrides)
            }
            // Edit > Find: the page's find bar replaces the text-field finder.
            CommandGroup(replacing: .textEditing) {
                ShellMenuButtons(groups: ShellMenus.find(model), overrides: model.shortcutOverrides)
            }
            CommandGroup(after: .toolbar) {
                ShellMenuButtons(groups: ShellMenus.viewPageAndSplit(model), overrides: model.shortcutOverrides)
                Divider()
                ShellMenuButtons(groups: ShellMenus.downloads(model), overrides: model.shortcutOverrides)
                Divider()
                ShellMenuButtons(groups: ShellMenus.library(model), overrides: model.shortcutOverrides)
                Divider()
                ShellMenuButtons(groups: ShellMenus.pictureInPicture(model), overrides: model.shortcutOverrides)
                Divider()
                ShellMenuButtons(groups: ShellMenus.zoom(model), overrides: model.shortcutOverrides)
            }
            CommandMenu("Tabs") {
                // Cmd+W — close the selected tab. There is no replaceable
                // placement for File > Close Window, so BrowserView strips
                // its key equivalent on launch, leaving this the sole ⌘W.
                // Named for what it does to the selected tab ("Archive Tab" in Today).
                Button(model.closeTabMenuTitle) {
                    guard ShellMenus.keyWindowTakesCommands(model) else { return }
                    // A browser window that shows nothing closes (`closeShortcutClosesWindow`);
                    // here the windows are SwiftUI's own, so the key window closes itself.
                    if model.closeShortcutClosesWindow(in: model.store.keyWindowID) {
                        NSApp.keyWindow?.performClose(nil)
                    } else {
                        model.closeSelectedTabOrPrivateWindow()
                    }
                }
                .keyboardShortcut("w")
                .disabled(!ShellMenus.keyWindowTakesCommands(model))
                ShellMenuButtons(groups: ShellMenus.reopenClosedTab(model), overrides: model.shortcutOverrides)
                Divider()
                ShellMenuButtons(groups: ShellMenus.tabNavigation(model), overrides: model.shortcutOverrides)
                ShellMenuButtons(groups: ShellMenus.tabSwitcher(model), overrides: model.shortcutOverrides)
                Divider()
                ShellMenuButtons(groups: ShellMenus.tabPositions(model), overrides: model.shortcutOverrides)
                Divider()
                ShellMenuButtons(groups: ShellMenus.sidebarItems(model), overrides: model.shortcutOverrides)
            }
            CommandMenu("Spaces") {
                ShellMenuButtons(groups: ShellMenus.spaces(model), overrides: model.shortcutOverrides)
            }
            CommandGroup(replacing: .help) {
                Button("Watch the Sunrise Again") { appDelegate.watchSunriseAgain() }
            }
            CommandGroup(after: .windowArrangement) {
                Divider()
                ShellMenuButtons(groups: ShellMenus.taskManager(model), overrides: model.shortcutOverrides)
                Divider()
                ShellMenuButtons(groups: ShellMenus.littleArcs(model), overrides: model.shortcutOverrides)
            }
        }

        Window(AirTrafficControlWindow.title, id: "airTrafficControl") {
            AirTrafficControlView(model: model)
        }
        .defaultSize(AirTrafficControlWindow.defaultContentSize)
        .windowResizability(.contentSize)

        Settings {
            SettingsTabsView(model: model)
        }
    }
}
