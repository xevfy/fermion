import Foundation
import TelegramCore
import XCTest
@testable import SettingsUI

final class FermionProxyListMetadataTests: XCTestCase {
    private func proxy(password: String, host: String = "proxy.example.com") -> ProxyServerSettings {
        ProxyServerSettings(host: host, port: 1080, connection: .socks5(username: "sample-user", password: password))
    }

    func testPinningPreservesOrderAndSeparatesProxiesWithDifferentCredentials() throws {
        let first = proxy(password: "first-local-test-password")
        let second = proxy(password: "second-local-test-password")
        let third = proxy(password: "third-local-test-password")
        var metadata = FermionProxyListMetadata()
        metadata.save(second, replacing: nil, name: "Home", pinned: true)
        metadata.save(third, replacing: nil, name: "Work", pinned: true)

        let packed = try JSONEncoder().encode(metadata)
        let restored = try JSONDecoder().decode(FermionProxyListMetadata.self, from: packed)
        XCTAssertEqual(restored.ordered([first, third, second, first]).map(\.server), [third, second, first])
        XCTAssertEqual(restored[second].name, "Home")
        XCTAssertEqual(restored[first], FermionProxyMetadata())
        let text = try XCTUnwrap(String(data: packed, encoding: .utf8))
        XCTAssertFalse(text.contains("second-local-test-password"))
        XCTAssertFalse(text.contains("sample-user"))
    }

    func testEditingCarriesTheNameAndPinToTheUpdatedAddress() {
        let original = proxy(password: "test")
        let edited = proxy(password: "test", host: "updated.example.com")
        var metadata = FermionProxyListMetadata()
        metadata.save(original, replacing: nil, name: "  Home\n ", pinned: true)
        metadata.save(edited, replacing: original, name: nil, pinned: nil)
        XCTAssertEqual(metadata[edited], FermionProxyMetadata(name: "Home", pinned: true))
        XCTAssertEqual(metadata[original], FermionProxyMetadata())

        metadata.save(edited, replacing: nil, name: nil, pinned: nil)
        XCTAssertTrue(metadata[edited].pinned)
        metadata.retain(servers: [original])
        XCTAssertEqual(metadata[edited], FermionProxyMetadata())
    }

    func testRegionIsOptionalInOldMetadataAndCanBeChangedOrCleared() throws {
        let legacy = Data(#"{"name":"Home","pinned":true}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(FermionProxyMetadata.self, from: legacy),
                       FermionProxyMetadata(name: "Home", pinned: true))
        let original = proxy(password: "fixture")
        let edited = proxy(password: "fixture", host: "updated.example.com")
        var metadata = FermionProxyListMetadata()
        metadata.save(original, replacing: nil, name: nil, pinned: nil, region: " de ")
        metadata.save(edited, replacing: original, name: nil, pinned: nil)
        XCTAssertEqual(metadata[edited].region, "DE")
        metadata.save(edited, replacing: nil, name: nil, pinned: nil, region: "")
        XCTAssertNil(metadata[edited].region)
        XCTAssertNil(FermionProxyMetadata.normalizedRegion("1E"))
    }
}
