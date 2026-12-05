import Foundation

/// Which kind of device the sync's words are for. The Mac's words are the ones Settings has
/// always had, and each text keeps its old name for them. The phone's are for Darni on iPhone,
/// iPad and iPhone Duo, which say "this device", since one app runs on all three.
public enum SyncDevice: String, CaseIterable, Sendable {
    case mac
    case phone

    /// "this Mac", "this device", in a sentence.
    public var this: String { self == .mac ? "this Mac" : "this device" }
    /// "This Mac", "This device", at the start of a sentence.
    public var thisAtStart: String { self == .mac ? "This Mac" : "This device" }
    /// "another Mac", "another device".
    public var another: String { self == .mac ? "another Mac" : "another device" }
    /// "other Macs", "other devices".
    public var others: String { self == .mac ? "other Macs" : "other devices" }
    /// "Other Macs", "Other devices", at the start of a sentence.
    public var othersAtStart: String { self == .mac ? "Other Macs" : "Other devices" }
}
