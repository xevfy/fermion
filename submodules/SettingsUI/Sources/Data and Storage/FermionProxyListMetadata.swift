import CryptoKit
import Foundation
import Postbox
import TelegramCore

struct FermionProxyMetadata: Codable, Equatable {
    var name = ""
    var pinned = false
    var region: String? = nil

    static func normalizedName(_ value: String) -> String {
        let visible = value.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        let trimmed = String(String.UnicodeScalarView(visible)).trimmingCharacters(in: .whitespacesAndNewlines)
        return String(trimmed.prefix(64))
    }

    static func normalizedRegion(_ value: String) -> String? {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard value.utf8.count == 2, value.utf8.allSatisfy({ (65 ... 90).contains($0) }) else { return nil }
        return value
    }
}

struct FermionProxyListMetadata: Codable, Equatable {
    static let key = ValueBoxKey("fermion.proxy-list.metadata.v1")
    private var entries: [String: FermionProxyMetadata] = [:]

    private func identifier(for server: ProxyServerSettings) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(server) else { return nil }
        return Data(SHA256.hash(data: data)).base64EncodedString()
    }

    subscript(server: ProxyServerSettings) -> FermionProxyMetadata {
        get { identifier(for: server).flatMap { entries[$0] } ?? FermionProxyMetadata() }
        set {
            guard let identifier = identifier(for: server) else { return }
            entries[identifier] = newValue == FermionProxyMetadata() ? nil : newValue
        }
    }

    mutating func save(_ server: ProxyServerSettings, replacing former: ProxyServerSettings?, name: String?, pinned: Bool?, region: String? = nil) {
        let previous = former.map { self[$0] } ?? FermionProxyMetadata()
        var metadata = previous == FermionProxyMetadata() ? self[server] : previous
        if let name { metadata.name = FermionProxyMetadata.normalizedName(name) }
        if let pinned { metadata.pinned = pinned }
        if let region { metadata.region = FermionProxyMetadata.normalizedRegion(region) }
        if let former, former != server { self[former] = FermionProxyMetadata() }
        self[server] = metadata
    }

    mutating func retain(servers: [ProxyServerSettings]) {
        let retained = Set(servers.compactMap(identifier(for:)))
        entries = entries.filter { retained.contains($0.key) }
    }

    func ordered(_ servers: [ProxyServerSettings]) -> [(server: ProxyServerSettings, metadata: FermionProxyMetadata)] {
        var seen = Set<ProxyServerSettings>()
        let entries = servers.filter { seen.insert($0).inserted }.map { (server: $0, metadata: self[$0]) }
        return entries.filter { $0.metadata.pinned } + entries.filter { !$0.metadata.pinned }
    }

    static func update(transaction: AccountManagerModifier<TelegramAccountManagerTypes>, _ change: (inout FermionProxyListMetadata) -> Void) {
        transaction.updateSharedData(key, { entry in
            var value = entry?.get(FermionProxyListMetadata.self) ?? FermionProxyListMetadata()
            change(&value)
            return value.entries.isEmpty ? nil : PreferencesEntry(value)
        })
    }
}
