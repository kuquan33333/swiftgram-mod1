import XCTest
import SGProxyManager

final class ProxyProbeTests: XCTestCase {
    func testHTTPDictionary() throws {
        let profile = SGProxyProfile(name: "VN-01", kind: .http, host: "1.2.3.4", port: 8080, username: "u")
        let dict = try SGProxyProbeBuilder.proxyDictionary(profile: profile, password: "p")
        XCTAssertEqual(dict["HTTPProxy"] as? String, "1.2.3.4")
        XCTAssertEqual(dict["HTTPPort"] as? Int, 8080)
        XCTAssertEqual(dict["HTTPSProxy"] as? String, "1.2.3.4")
        XCTAssertEqual(dict["HTTPProxyUsername"] as? String, "u")
    }

    func testSocksDictionaryAndMTProtoUnsupported() throws {
        let socks = SGProxyProfile(name: "S", kind: .socks5, host: "5.6.7.8", port: 1080)
        let dict = try SGProxyProbeBuilder.proxyDictionary(profile: socks, password: nil)
        XCTAssertEqual(dict["SOCKSProxy"] as? String, "5.6.7.8")
        XCTAssertEqual(dict["SOCKSPort"] as? Int, 1080)
        let mtproto = SGProxyProfile(name: "M", kind: .mtproto, host: "5.6.7.8", port: 443)
        XCTAssertThrowsError(try SGProxyProbeBuilder.proxyDictionary(profile: mtproto, password: nil)) {
            XCTAssertEqual($0 as? SGProxyProbeError, .unsupportedKind(.mtproto))
        }
    }

    func testParseExitIP() throws {
        XCTAssertEqual(try SGProxyProbeBuilder.parseExitIP(data: Data(#"{"ip":"203.0.113.7"}"#.utf8)), "203.0.113.7")
        XCTAssertEqual(try SGProxyProbeBuilder.parseExitIP(data: Data("203.0.113.8\n".utf8)), "203.0.113.8")
        XCTAssertEqual(try SGProxyProbeBuilder.parseExitIP(data: Data(#"{"origin":"203.0.113.9, 10.0.0.1"}"#.utf8)), "203.0.113.9")
        XCTAssertThrowsError(try SGProxyProbeBuilder.parseExitIP(data: Data("not-an-ip".utf8)))
    }
}
