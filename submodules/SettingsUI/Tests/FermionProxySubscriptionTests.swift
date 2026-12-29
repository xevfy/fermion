import Foundation
import XCTest
@testable import SettingsUI

final class FermionProxySubscriptionTests: XCTestCase {
    private let url = URL(string: "https://vpn.example.com/subscription")!

    func testConnectionStatusUsesSelectedProxyAddress() {
        let host = "vpn.example.com"
        XCTAssertEqual(FermionProxySubscriptionConnectionStatus(.online(proxyAddress: host), proxyHost: host), .connected)
        XCTAssertEqual(FermionProxySubscriptionConnectionStatus(.online(proxyAddress: nil), proxyHost: host), .connecting)
        XCTAssertEqual(FermionProxySubscriptionConnectionStatus(.online(proxyAddress: "other.example.com"), proxyHost: host), .connecting)
        XCTAssertEqual(FermionProxySubscriptionConnectionStatus(.updating(proxyAddress: host), proxyHost: host), .synchronizing)
        XCTAssertEqual(FermionProxySubscriptionConnectionStatus(.connecting(proxyAddress: host, proxyHasConnectionIssues: true), proxyHost: host), .proxyNotResponding)
        XCTAssertEqual(FermionProxySubscriptionConnectionStatus(.waitingForNetwork, proxyHost: host), .waitingForNetwork)
    }

    func testParsesVMessURIAndQRCodeInOneSubscription() throws {
        let id = "48525516-1ea9-4882-a87b-beaa0f210dc4"
        let qr = try JSONSerialization.data(withJSONObject: ["add": "older.example.com", "port": "443", "id": id])
        let list = "vmess://\(id)@newer.example.com:8443?type=tcp\nvmess://\(qr.base64EncodedString())"
        let nodes = FermionProxySubscriptionParser.parse(Data(list.utf8))
        XCTAssertEqual(nodes.map(\.kind), [.vmess, .vmess])
        XCTAssertEqual(nodes.map(\.endpoint), ["newer.example.com:8443", "older.example.com:443"])
    }

    func testMissingHWIDTakesPrecedenceOverLegacyLimitFlag() throws {
        let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: [
            "X-Hwid-Active": "true", "X-Hwid-Limit": "true", "X-Hwid-Not-Supported": "true"
        ]))
        XCTAssertThrowsError(try FermionProxySubscriptionLoader.validateResponse(response)) { error in
            XCTAssertEqual(error as? FermionProxySubscriptionError, .hwidRequired)
        }
    }

    func testDeviceLimitAndRegularHTTPFailures() throws {
        let cases: [(Int, [String: String], FermionProxySubscriptionError?)] = [
            (200, ["x-hwid-max-devices-reached": "true"], .deviceLimit),
            (200, ["x-hwid-limit": "1"], .deviceLimit),
            (404, ["x-hwid-not-supported": "true"], .hwidRequired),
            (404, [:], .httpStatus(404)),
            (200, ["x-hwid-active": "true", "x-hwid-limit": "false"], nil),
            (200, [:], nil)
        ]
        for (status, headers, expected) in cases {
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers))
            if let expected {
                XCTAssertThrowsError(try FermionProxySubscriptionLoader.validateResponse(response)) { error in
                    XCTAssertEqual(error as? FermionProxySubscriptionError, expected)
                }
            } else {
                XCTAssertNoThrow(try FermionProxySubscriptionLoader.validateResponse(response))
            }
        }
    }

    func testRedirectsOnlySendDeviceHeadersToTheOriginalProvider() throws {
        let provider = try XCTUnwrap(FermionProxySubscriptionLoader.provider(for: url))
        let headers = ["x-hwid": UUID().uuidString, "x-device-os": "iOS", "x-ver-os": "26.6.0"]
        let cases = [
            ("https://VPN.example.com:443/new-subscription", true),
            ("https://vpn.example.com:8443/new-subscription", false),
            ("https://other.example.com/new-subscription", false)
        ]
        for (target, sameOrigin) in cases {
            var request = URLRequest(url: try XCTUnwrap(URL(string: target)))
            if !sameOrigin {
                for (header, value) in headers { request.setValue(value, forHTTPHeaderField: header) }
            }
            let redirect = try XCTUnwrap(FermionProxySubscriptionLoader.redirectRequest(request, provider: provider, deviceHeaders: headers))
            for (header, value) in headers {
                XCTAssertEqual(redirect.value(forHTTPHeaderField: header), sameOrigin ? value : nil, target)
            }
        }
        let insecure = URLRequest(url: try XCTUnwrap(URL(string: "http://vpn.example.com/subscription")))
        XCTAssertNil(FermionProxySubscriptionLoader.redirectRequest(insecure, provider: provider, deviceHeaders: headers))
    }
}
