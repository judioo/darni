import XCTest
@testable import SidebarModel

final class LocalHostTests: XCTestCase {
    func testHostsOnThisDeviceOrNetworkAreLocal() {
        for host in ["localhost", "app.localhost", "printer.local", "nas.internal", "router.home.arpa", "box.lan",
                     "wiki.intranet", "intranet", "192.168.1.1", "10.0.0.1", "127.0.0.1", "[::1]", "fe80::1",
                     "0x7f000001", "1.2.3.4", "LOCALHOST", "printer.local.", "localhost.."] {
            XCTAssertTrue(LocalHost.isLocal(host), host)
        }
    }

    func testPublicNamesAreNotLocal() {
        for host in ["example.com", "www.example.com", "news.bbc.co.uk", "localhost.example.com", "my.local.example.org",
                     "EXAMPLE.COM.", "123.example.com"] {
            XCTAssertFalse(LocalHost.isLocal(host), host)
        }
    }
}
