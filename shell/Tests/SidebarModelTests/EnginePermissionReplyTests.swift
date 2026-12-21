import XCTest
@testable import SidebarModel

/// Security N1 (the verify copy's on-screen run of 2026-12-21): an Allow for notifications makes
/// the engine ask macOS for notification authorization, and macOS showed "“Darni” Notifications"
/// on a verify copy. Outside the person's own run that Allow never reaches the engine.
final class EnginePermissionReplyTests: XCTestCase {
    private let notifications = [PermissionType.notifications]

    func testANotificationsAllowIsWithheldOutsideThePersonsRun() {
        let reply = EnginePermissionReply.reply(.allow, persist: true, types: notifications, systemNotifications: false)
        XCTAssertEqual(reply.decision, .dismiss, "dismiss stores nothing and grants nothing")
        XCTAssertFalse(reply.persist)
        XCTAssertTrue(reply.withheld)
    }

    func testThePersonsOwnRunAllowsAsAnswered() {
        for persist in [true, false] {
            let reply = EnginePermissionReply.reply(.allow, persist: persist, types: notifications, systemNotifications: true)
            XCTAssertEqual(reply.decision, .allow)
            XCTAssertEqual(reply.persist, persist)
            XCTAssertFalse(reply.withheld)
        }
    }

    func testEveryOtherAnswerGoesAsItIs() {
        for decision in [PermissionDecision.deny, .dismiss] {
            for persons in [true, false] {
                let reply = EnginePermissionReply.reply(decision, persist: true, types: notifications, systemNotifications: persons)
                XCTAssertEqual(reply.decision, decision)
                XCTAssertEqual(reply.persist, true)
                XCTAssertFalse(reply.withheld)
            }
        }
        for types in [[PermissionType("geolocation")], [PermissionType("camera_stream"), PermissionType("mic_stream")], []] {
            let reply = EnginePermissionReply.reply(.allow, persist: true, types: types, systemNotifications: false)
            XCTAssertEqual(reply.decision, .allow, "\(types.map(\.key))")
            XCTAssertFalse(reply.withheld)
        }
        // A request that holds notifications among others is withheld whole.
        let mixed = EnginePermissionReply.reply(.allow, persist: true, types: [PermissionType("geolocation"), .notifications],
                                                systemNotifications: false)
        XCTAssertEqual(mixed.decision, .dismiss)
    }

    /// This test process is not the person's run, as a verify copy is not: withheld.
    func testThisProcessWithholdsIt() {
        XCTAssertFalse(PersonalResource.systemNotifications.isPersons)
        XCTAssertTrue(EnginePermissionReply.reply(.allow, persist: true, types: notifications).withheld)
        XCTAssertFalse(PersonalResource.isPersons(.systemNotifications, place: .person, bundleID: BundleIdentity.verifyIdentifier,
                                                  environment: [:], testProcess: false), "a verify copy, even on the person's folder")
        XCTAssertTrue(PersonalResource.isPersons(.systemNotifications, place: .person, bundleID: BundleIdentity.productIdentifier,
                                                 environment: [:], testProcess: false), "the person's own Darni asks as before")
        XCTAssertFalse(PersonalResource.exceptions.contains { $0.resource == .systemNotifications }, "no exception for it")
    }
}
