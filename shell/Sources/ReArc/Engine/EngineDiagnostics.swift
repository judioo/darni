import Foundation

/// What the engine reports about itself for the self-test (no product behaviour reads these).
/// The replies are JSON; these are their shapes, parsed here so the parsing is tested without an
/// engine. The calls are in `ChromiumEngineDiagnostics`.
enum EngineDiagnostics {
    /// Feature `native_messaging_own_directory` (ABI 1.75, engine patch tab/107, security NM-01).
    static let nativeMessagingFeature = "native_messaging_own_directory"
    /// Feature `safe_browsing_tab_state` (ABI 1.76, engine patch tab/108).
    static let safeBrowsingTabStateFeature = "safe_browsing_tab_state"
    /// Feature `external_extensions_own_directory` (ABI 1.77, engine patch tab/109, security EX-01).
    static let externalExtensionsFeature = "external_extensions_own_directory"

    /// Where the engine looks for native messaging hosts.
    struct NativeMessagingState: Equatable {
        /// `<user data>/NativeMessagingHosts`: the folder the shell fills.
        var userDirectory: String
        /// What Chromium calls the system-wide folder. With the engine's fix, the same folder.
        var systemDirectory: String
        /// The engine's own word that the two are one.
        var own: Bool
        /// The manifest the engine would launch for the asked host name; nil when there is none
        /// or no name was asked.
        var manifest: String?

        /// Nil when the engine reads only the user folder inside `userDataDir`; else what is wrong.
        func problem(userDataDir: URL) -> String? {
            let expected = userDataDir.appendingPathComponent("NativeMessagingHosts", isDirectory: true)
            func same(_ a: String, _ b: URL) -> Bool {
                URL(fileURLWithPath: a, isDirectory: true).resolvingSymlinksInPath().standardizedFileURL.path
                    == b.resolvingSymlinksInPath().standardizedFileURL.path
            }
            if !same(userDirectory, expected) { return "the engine's user folder is \(userDirectory), not \(expected.path)" }
            if !own || systemDirectory != userDirectory {
                return "the engine still reads a system-wide folder for native messaging hosts: \(systemDirectory)"
            }
            return nil
        }
    }

    static func nativeMessagingState(json: Data) -> NativeMessagingState? {
        guard let object = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let user = object["user_directory"] as? String, !user.isEmpty,
              let system = object["system_directory"] as? String, !system.isEmpty,
              let own = object["own"] as? Bool else { return nil }
        return NativeMessagingState(userDirectory: user, systemDirectory: system, own: own, manifest: object["manifest"] as? String)
    }

    /// Where the engine reads "external extensions" from: files that name an extension to install.
    struct ExternalExtensionsState: Equatable {
        /// The engine's data folder.
        var userDataDirectory: String
        /// `<user data>/External Extensions`: the per-user folder, inside Darni's own data.
        var userDirectory: String
        /// What the engine's system-wide provider reads. With the engine's fix, a folder inside
        /// the data folder that nothing creates (not Google Chrome's folder under /Library).
        var systemDirectory: String
        /// The engine's own word that the system folder is inside the data folder.
        var own: Bool
        /// The files that provider would take from its folder now.
        var systemFiles: [String]

        /// Nil when the system-wide provider reads nothing and from inside `userDataDir`; else
        /// what is wrong.
        func problem(userDataDir: URL) -> String? {
            func path(_ url: URL) -> String { EngineDiagnostics.resolvedPath(url) }
            let root = path(userDataDir)
            if path(URL(fileURLWithPath: userDataDirectory, isDirectory: true)) != root {
                return "the engine's data folder is \(userDataDirectory), not \(userDataDir.path)"
            }
            let system = path(URL(fileURLWithPath: systemDirectory, isDirectory: true))
            if !own || !system.hasPrefix(root + "/") {
                return "the engine still reads a system-wide folder for external extensions: \(systemDirectory)"
            }
            if !systemFiles.isEmpty {
                return "the engine's system-wide provider of external extensions would take \(systemFiles.joined(separator: ", ")) from \(systemDirectory)"
            }
            return nil
        }
    }

    /// A path with its symbolic links resolved, also for a folder that does not exist: Foundation
    /// resolves only paths that exist, so an existing `/var/folders/…` becomes `/var/…` while an
    /// absent folder under `/private/var/folders/…` keeps `/private` (the 159 engine reports such a
    /// folder by its real path). The nearest existing folder is resolved and the rest appended.
    static func resolvedPath(_ url: URL) -> String {
        var existing = url.standardizedFileURL
        var rest: [String] = []
        while !FileManager.default.fileExists(atPath: existing.path), existing.pathComponents.count > 1 {
            rest.insert(existing.lastPathComponent, at: 0)
            existing.deleteLastPathComponent()
        }
        var resolved = existing.resolvingSymlinksInPath().standardizedFileURL
        for component in rest { resolved.appendPathComponent(component) }
        return resolved.standardizedFileURL.path
    }

    static func externalExtensionsState(json: Data) -> ExternalExtensionsState? {
        guard let object = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let root = object["user_data_directory"] as? String, !root.isEmpty,
              let user = object["user_directory"] as? String, !user.isEmpty,
              let system = object["system_directory"] as? String, !system.isEmpty,
              let own = object["own"] as? Bool,
              let files = object["system_files"] as? [String] else { return nil }
        return ExternalExtensionsState(userDataDirectory: root, userDirectory: user, systemDirectory: system, own: own, systemFiles: files)
    }

    /// The helpers of Safe Browsing a tab must hold, by their names in the engine's reply.
    /// `client_side_detection_host` is the phishing detection that runs on the page itself.
    static let requiredSafeBrowsingHelpers = ["compiled", "navigation_observer", "async_check_tracker", "password_reuse_client",
                                              "tab_observer", "client_side_detection_host", "trigger_creator"]

    /// Every boolean of the reply by name, or nil for a reply that is not such an object.
    static func safeBrowsingTabState(json: Data) -> [String: Bool]? {
        guard let object = try? JSONSerialization.jsonObject(with: json) as? [String: Any], !object.isEmpty else { return nil }
        var state: [String: Bool] = [:]
        for (key, value) in object {
            // JSONSerialization gives numbers for booleans too; only real booleans count.
            guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
            state[key] = number.boolValue
        }
        return state
    }

    /// Nil when the tab holds every helper and is no Chromium tab; else what is wrong.
    /// `chromium_tab` must be false: a tab of the shell's has no browser window, and nothing in
    /// Chromium may take it for one that has.
    static func safeBrowsingProblem(_ state: [String: Bool]) -> String? {
        let missing = requiredSafeBrowsingHelpers.filter { state[$0] != true }
        if !missing.isEmpty { return "the tab lacks \(missing.joined(separator: ", "))" }
        guard let chromiumTab = state["chromium_tab"] else { return "the reply does not say whether Chromium takes the tab for one of its own" }
        return chromiumTab ? "Chromium takes the tab for one with a browser window" : nil
    }
}
