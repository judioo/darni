import XCTest
@testable import SidebarModel

/// The rules for other apps' AppleScript commands (agent integration step 3;
/// security/PRE-agent-integration-applescript.md).
final class ScriptingControlTests: XCTestCase {
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    // MARK: Ruling 1: the switch

    func testTheSwitchIsOffUntilThePersonTurnsItOn() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "rearc-scripting-\(UUID().uuidString)"))
        XCTAssertFalse(ScriptingControlPreference.isOn(in: defaults), "absent: off")
        defaults.set(true, forKey: ScriptingControlPreference.key)
        XCTAssertTrue(ScriptingControlPreference.isOn(in: defaults))
    }

    func testTheSwitchSaysWhatAnAllowedAppCanDo() {
        let text = ScriptingControlPreference.detail
        for needed in ["Automation", "list your spaces", "switch to a space", "open a web address", "Terminal",
                       "every script", "send those names to its provider", "never see your tabs", "private windows"] {
            XCTAssertTrue(text.contains(needed), "the switch's text says: \(needed)")
        }
    }

    // MARK: Ruling 2: ids and what is listed

    func testIdsAreRandomPerLaunchAndNeverTheSyncID() {
        let space = UUID()
        var first = ScriptSpaceTokens()
        let token = first.token(for: space)
        XCTAssertEqual(first.token(for: space), token, "stable while Darni runs")
        XCTAssertEqual(first.space(for: token), space)
        XCTAssertEqual(first.space(for: " \(token) "), space, "a pasted id with spaces around it")
        XCTAssertFalse(token.lowercased().contains(space.uuidString.lowercased()))
        XCTAssertFalse(token.lowercased().contains(space.uuidString.lowercased().prefix(8)))
        var nextLaunch = ScriptSpaceTokens()
        XCTAssertNotEqual(nextLaunch.token(for: space), token, "a new launch gives a new id")
        XCTAssertNil(nextLaunch.space(for: token), "an old id names nothing")
        XCTAssertNil(first.space(for: space.uuidString), "the sync id is no id here")
    }

    func testTokensNeverCollide() {
        var values: [UInt64] = [7, 7, 9]
        var tokens = ScriptSpaceTokens(random: { values.isEmpty ? 1 : values.removeFirst() })
        let a = tokens.token(for: UUID()), b = tokens.token(for: UUID())
        XCTAssertNotEqual(a, b)
        XCTAssertEqual(a, "space-0000000000000007")
    }

    func testListingNamesSpacesKindsAndProfilesOnly() throws {
        let store = SidebarStore(spaces: [Space(name: "Work", sortRank: "a")])
        let personal = store.activeProfileID
        let bank = store.addSpace(name: "Bank", profileID: personal)
        let container = try XCTUnwrap(store.createContainer(forSpace: bank.id))
        let old = store.addSpace(name: "Old", profileID: personal)
        XCTAssertNil(store.archiveSpace(old.id))
        _ = store.addTab(kind: .today, title: "Secret title", url: URL(string: "https://secret.test/path?token=1")!)
        var tokens = ScriptSpaceTokens()
        let rows = ScriptSpaceListing.rows(in: store, tokens: &tokens)
        let profileName = try XCTUnwrap(store.profile(withID: personal)).name
        XCTAssertEqual(rows.map(\.name), ["Work", "Bank"], "archived spaces are not listed")
        XCTAssertEqual(rows.map(\.kind), [.profile, .container])
        XCTAssertEqual(rows.map(\.profile), [profileName, container.name])
        for row in rows {
            XCTAssertEqual(Set(row.record.keys), ["id", "name", "kind", "profile"], "nothing else reaches an app")
            XCTAssertFalse(row.record.values.contains { $0.contains("secret") || $0.contains(personal.uuidString) || $0.contains("/") })
        }
        XCTAssertEqual(ScriptSpaceListing.space(for: rows[1].id, in: store, tokens: tokens)?.id, bank.id)
        XCTAssertNil(ScriptSpaceListing.space(for: tokens.token(for: old.id), in: store, tokens: tokens), "an archived space cannot be targeted")
    }

    // MARK: Ruling 3: addresses

    func testOnlyHTTPAndHTTPSAddressesOpen() {
        func ok(_ text: String) -> String? { try? ScriptURLPolicy.validate(text).get().absoluteString }
        XCTAssertEqual(ok("https://example.com/a?b=c"), "https://example.com/a?b=c")
        XCTAssertEqual(ok("http://example.com"), "http://example.com")
        XCTAssertEqual(ok("example.com/docs"), "https://example.com/docs", "a typed bare host gets https")
        XCTAssertEqual(ok("localhost:3000/app"), "https://localhost:3000/app", "a host and port is no scheme")
        XCTAssertEqual(ok("http://127.0.0.1:8080/"), "http://127.0.0.1:8080/", "loopback is allowed")
        XCTAssertEqual(ok("http://192.168.1.10/"), "http://192.168.1.10/", "private addresses are allowed")
        XCTAssertEqual(ok("  HTTPS://Example.com  "), "HTTPS://Example.com")
        for refused in ["file:///etc/passwd", "javascript:alert(1)", "data:text/html,<b>x</b>", "blob:https://a.test/1",
                        "about:blank", "chrome://settings", "chrome-extension://abcdefghijklmnop/x.html",
                        "view-source:https://a.test", "darni://x", "rearc://x", "ftp://a.test", "mailto:a@b.test",
                        "hello world", "search terms", "", "https://", "https:// a.test"] {
            XCTAssertEqual(ScriptURLPolicy.validate(refused).failureValue, .notWebAddress, refused)
        }
        XCTAssertEqual(ScriptURLPolicy.validate("https://user:pass@a.test/").failureValue, .userInfo)
        XCTAssertEqual(ScriptURLPolicy.validate("https://user@a.test/").failureValue, .userInfo)
        let long = "https://a.test/" + String(repeating: "x", count: ScriptURLPolicy.maxBytes)
        XCTAssertEqual(ScriptURLPolicy.validate(long).failureValue, .tooLong)
        XCTAssertNotNil(ok("https://a.test/" + String(repeating: "x", count: ScriptURLPolicy.maxBytes - 20)))
    }

    func testTheLogKeepsSchemeAndHostOnly() {
        let url = URL(string: "https://Docs.Example.com/private/path?token=abc#frag")!
        XCTAssertEqual(ScriptURLPolicy.logForm(url), "https://docs.example.com")
        let line = ScriptLogLine.make(sender: "com.apple.Terminal", command: .openURL, spaceToken: "space-00ab",
                                      url: url, outcome: .done("opened in the background"))
        XCTAssertEqual(line, "com.apple.Terminal open url space=space-00ab url=https://docs.example.com done: opened in the background")
        XCTAssertFalse(line.contains("token") || line.contains("private") || line.contains("frag"))
        let refused = ScriptLogLine.make(sender: "a b\nc", command: .focusSpace, spaceToken: "x y\nz", url: nil,
                                         outcome: .refused(.personActive))
        XCTAssertEqual(refused, "abc focus space space=xyz url=- refused: person active", "no line breaks or spaces from the sender")
    }

    // MARK: Ruling 5: the person's typing

    func testFocusWaitsTwoSecondsAfterInputAndForQuestions() {
        let input = start
        XCTAssertEqual(ScriptFocusRule.mayFocus(lastInput: input, questionOpen: false, now: start.addingTimeInterval(1.9)), .personActive)
        XCTAssertNil(ScriptFocusRule.mayFocus(lastInput: input, questionOpen: false, now: start.addingTimeInterval(2)))
        XCTAssertNil(ScriptFocusRule.mayFocus(lastInput: nil, questionOpen: false, now: start))
        XCTAssertEqual(ScriptFocusRule.mayFocus(lastInput: nil, questionOpen: true, now: start), .questionOpen)
        XCTAssertEqual(ScriptFocusRule.mayFocus(lastInput: start.addingTimeInterval(60), questionOpen: false, now: start), .personActive,
                       "a clock that went back: treated as active")
    }

    func testAnOpenedTabIsSelectedOnlyWhenIdleAndOnScreen() {
        let idle = start.addingTimeInterval(5)
        XCTAssertTrue(ScriptFocusRule.maySelectOpenedTab(lastInput: start, questionOpen: false, spaceOnScreen: true, now: idle))
        XCTAssertFalse(ScriptFocusRule.maySelectOpenedTab(lastInput: start, questionOpen: false, spaceOnScreen: false, now: idle))
        XCTAssertFalse(ScriptFocusRule.maySelectOpenedTab(lastInput: start, questionOpen: true, spaceOnScreen: true, now: idle))
        XCTAssertFalse(ScriptFocusRule.maySelectOpenedTab(lastInput: start, questionOpen: false, spaceOnScreen: true, now: start.addingTimeInterval(1)))
    }

    // MARK: Ruling 6: rate limits

    func testOpenURLTenInTenSecondsSixtyAnHourOneToastPerBurst() {
        var limits = ScriptRateLimits()
        var now = start
        for _ in 0..<10 { XCTAssertEqual(limits.ask(.openURL, by: "com.apple.Terminal", at: now), .allow) }
        XCTAssertEqual(limits.ask(.openURL, by: "com.apple.Terminal", at: now), .refuse(firstOfBurst: true))
        XCTAssertEqual(limits.ask(.openURL, by: "com.apple.Terminal", at: now), .refuse(firstOfBurst: false))
        XCTAssertEqual(limits.ask(.openURL, by: "com.other.App", at: now), .allow, "per sending app")
        // Refusals are not counted and not queued: room comes back with the window.
        now.addTimeInterval(10)
        XCTAssertEqual(limits.ask(.openURL, by: "com.apple.Terminal", at: now), .allow)
        // Ten every ten seconds: the hour's cap of 60 holds.
        var allowed = 11
        for second in stride(from: 10.0, to: 3600, by: 1) {
            if limits.ask(.openURL, by: "com.apple.Terminal", at: start.addingTimeInterval(second + 0.5)) == .allow { allowed += 1 }
        }
        XCTAssertEqual(allowed, 60, "at most 60 in any hour")
        XCTAssertEqual(limits.ask(.openURL, by: "com.apple.Terminal", at: start.addingTimeInterval(3600.1)), .allow, "the first ten are an hour old")
    }

    func testFocusOnceASecondAndListTenASecond() {
        var limits = ScriptRateLimits()
        XCTAssertEqual(limits.ask(.focusSpace, by: "a", at: start), .allow)
        XCTAssertEqual(limits.ask(.focusSpace, by: "a", at: start.addingTimeInterval(0.9)), .refuse(firstOfBurst: true))
        XCTAssertEqual(limits.ask(.focusSpace, by: "a", at: start.addingTimeInterval(1)), .allow)
        for _ in 0..<10 { XCTAssertEqual(limits.ask(.listSpaces, by: "a", at: start), .allow) }
        XCTAssertEqual(limits.ask(.listSpaces, by: "a", at: start.addingTimeInterval(0.5)), .refuse(firstOfBurst: true))
        XCTAssertEqual(limits.ask(.listSpaces, by: "a", at: start.addingTimeInterval(1)), .allow)
        XCTAssertEqual(limits.ask(.focusSpace, by: "a", at: start.addingTimeInterval(1.5)), .refuse(firstOfBurst: true), "commands are counted apart")
    }

    func testEveryRefusalHasItsOwnNumberAndText() {
        let all: [ScriptRefusal] = [.switchOff, .unknownSpace, .notWebAddress, .userInfo, .tooLong, .tooMany, .personActive, .questionOpen]
        XCTAssertEqual(Set(all.map(\.errorNumber)).count, all.count)
        XCTAssertTrue(ScriptRefusal.switchOff.message.contains(ScriptingControlPreference.label))
        XCTAssertTrue(all.allSatisfy { !$0.message.isEmpty && !$0.logReason.isEmpty })
    }
}

private extension Result {
    var failureValue: Failure? {
        if case .failure(let error) = self { return error }
        return nil
    }
}
