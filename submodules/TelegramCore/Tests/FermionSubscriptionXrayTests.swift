import Foundation
import SwiftSignalKit
import XCTest
@testable import TelegramCore

final class FermionSubscriptionXrayTests: XCTestCase {
    func testVerificationRetriesAndStopsWithTheFirstReachableResult() {
        let queue = Queue(name: "FermionSubscriptionXrayTests")
        let done = expectation(description: "Proxy answered after startup")
        var attempts = 0
        let disposable = fermionVerifySubscriptionProxy(attempt: {
            attempts += 1
            return .single(attempts == 2)
        }, retryDelays: [0.01, 0.01], queue: queue).start(next: { reachable in
            XCTAssertTrue(reachable)
            XCTAssertEqual(attempts, 2)
            done.fulfill()
        })
        defer { disposable.dispose() }
        wait(for: [done], timeout: 2.0)
    }

    func testVerificationReturnsFailureAfterItsRetryBudget() {
        let queue = Queue(name: "FermionSubscriptionXrayTests")
        let done = expectation(description: "Unavailable proxy was reported")
        var attempts = 0
        let disposable = fermionVerifySubscriptionProxy(attempt: {
            attempts += 1
            return .single(false)
        }, retryDelays: [0.01, 0.01], queue: queue).start(next: { reachable in
            XCTAssertFalse(reachable)
            XCTAssertEqual(attempts, 3)
            done.fulfill()
        })
        defer { disposable.dispose() }
        wait(for: [done], timeout: 2.0)
    }

    func testLegacyVMessAEADIsUsableAndObsoleteAuthenticationIsRejected() throws {
        func legacyLink(alterId: String) throws -> String {
            let qr: [String: String] = [
                "v": "2", "add": "example.com", "port": "443", "id": "48525516-1ea9-4882-a87b-beaa0f210dc4",
                "aid": alterId, "net": "ws", "host": "example.com", "path": "/ws", "tls": "tls", "sni": "example.com"
            ]
            return "vmess://" + (try JSONSerialization.data(withJSONObject: qr)).base64EncodedString()
        }
        let supported = try legacyLink(alterId: "0")
        let obsolete = try legacyLink(alterId: "16")
        let routes = FermionSubscriptionXray.outbounds(links: [obsolete, supported])
        XCTAssertEqual(routes.count, 1)
        XCTAssertEqual(routes.first?["protocol"] as? String, "vmess")
        let stream = routes.first?["streamSettings"] as? [String: Any]
        let websocket = stream?["wsSettings"] as? [String: Any]
        XCTAssertEqual(stream?["security"] as? String, "tls")
        XCTAssertEqual(websocket?["path"] as? String, "/ws")
    }
}
