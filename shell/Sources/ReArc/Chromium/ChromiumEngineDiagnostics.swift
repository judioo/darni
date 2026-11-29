#if REARC_CHROMIUM
import Darwin
import Foundation
import ReArcEngine

/// The engine's diagnostic calls (`EngineDiagnostics`), looked up with `dlsym` as the other calls
/// newer than this shell's header. Each returns nil on an engine without the feature or the
/// symbol, and on any refusal. Main thread, after ready.
enum ChromiumEngineDiagnostics {
    private typealias CopyByName = @convention(c) (UnsafePointer<CChar>?, UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?) -> ReArcStatus
    private typealias CopyByTab = @convention(c) (UInt64, UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?) -> ReArcStatus
    private typealias Copy = @convention(c) (UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?) -> ReArcStatus

    private static func take(_ json: UnsafeMutablePointer<CChar>?) -> Data? {
        guard let json else { return nil }
        defer { ReArcBufferFree(json) }
        return Data(bytes: json, count: strlen(json))
    }

    /// `ReArcEngineCopyNativeMessagingState` (ABI 1.75). `hostName` nil: the two folders only.
    static func nativeMessagingState(hostName: String? = nil) -> EngineDiagnostics.NativeMessagingState? {
        guard ReArcEngineHasFeature(EngineDiagnostics.nativeMessagingFeature),
              let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "ReArcEngineCopyNativeMessagingState") else { return nil }
        let call = unsafeBitCast(symbol, to: CopyByName.self)
        var json: UnsafeMutablePointer<CChar>?
        let status = hostName.map { name in name.withCString { call($0, &json) } } ?? call(nil, &json)
        guard status == .rearcOK, let data = take(json) else { return nil }
        return EngineDiagnostics.nativeMessagingState(json: data)
    }

    /// `ReArcEngineCopyExternalExtensionsState` (ABI 1.77).
    static func externalExtensionsState() -> EngineDiagnostics.ExternalExtensionsState? {
        guard ReArcEngineHasFeature(EngineDiagnostics.externalExtensionsFeature),
              let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "ReArcEngineCopyExternalExtensionsState") else { return nil }
        var json: UnsafeMutablePointer<CChar>?
        guard unsafeBitCast(symbol, to: Copy.self)(&json) == .rearcOK, let data = take(json) else { return nil }
        return EngineDiagnostics.externalExtensionsState(json: data)
    }

    /// `ReArcTabCopySafeBrowsingState` (ABI 1.76) for an engine tab ID.
    static func safeBrowsingTabState(tab: UInt64) -> [String: Bool]? {
        guard ReArcEngineHasFeature(EngineDiagnostics.safeBrowsingTabStateFeature),
              let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "ReArcTabCopySafeBrowsingState") else { return nil }
        var json: UnsafeMutablePointer<CChar>?
        guard unsafeBitCast(symbol, to: CopyByTab.self)(tab, &json) == .rearcOK, let data = take(json) else { return nil }
        return EngineDiagnostics.safeBrowsingTabState(json: data)
    }
}
#endif
