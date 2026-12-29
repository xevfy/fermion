import Foundation

struct FermionSubscriptionNode: Equatable {
    enum Kind: String {
        case mtproto, socks5, vless, vmess, trojan, ss

        var supportsTelegram: Bool { self == .mtproto || self == .socks5 }
    }

    let kind: Kind
    let name: String?
    let host: String
    let port: Int
    let url: URL

    var endpoint: String {
        let displayHost = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        return "\(displayHost):\(port)"
    }
}

enum FermionProxySubscriptionParser {
    static let maximumInput = 512 * 1024
    private static let maximumNodes = 200

    static func parse(_ data: Data) -> [FermionSubscriptionNode] {
        guard data.count <= maximumInput, let text = String(data: data, encoding: .utf8) else { return [] }
        let plain = parseLines(text)
        if !plain.isEmpty { return plain }
        let base64 = text.filter { !$0.isWhitespace && $0 != "\u{FEFF}" }
        guard let decoded = decodedBase64(base64), let list = String(data: decoded, encoding: .utf8) else { return [] }
        return parseLines(list)
    }

    private static func parseLines(_ text: String) -> [FermionSubscriptionNode] {
        var seen = Set<URL>()
        var nodes: [FermionSubscriptionNode] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let item = line.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\u{FEFF}")))
            guard item.utf8.count <= 4_096, let url = URL(string: item), let node = parseNode(url),
                  seen.insert(url).inserted else { continue }
            nodes.append(node)
            if nodes.count == maximumNodes { break }
        }
        return nodes
    }

    private static func parseNode(_ url: URL) -> FermionSubscriptionNode? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased() else { return nil }

        let host = components.host?.lowercased()
        let path = components.path.lowercased()
        let name = label(components.fragment)
        switch scheme {
        case "tg", "https":
            let kind: FermionSubscriptionNode.Kind
            if (scheme == "tg" && host == "proxy" && path.isEmpty) || (scheme == "https" && host == "t.me" && path == "/proxy") {
                kind = .mtproto
            } else if (scheme == "tg" && host == "socks" && path.isEmpty) || (scheme == "https" && host == "t.me" && path == "/socks") {
                kind = .socks5
            } else {
                return nil
            }
            let query = components.queryItems ?? []
            let servers = query.filter { $0.name == "server" }
            let ports = query.filter { $0.name == "port" }
            let secrets = query.filter { $0.name == "secret" }
            guard servers.count == 1, ports.count == 1,
                  kind != .mtproto || (secrets.count == 1 && secrets[0].value?.isEmpty == false)
            else { return nil }
            return node(kind, url: url, name: name, host: servers[0].value, port: ports[0].value.flatMap(Int.init))
        case "vless", "trojan":
            guard let kind = FermionSubscriptionNode.Kind(rawValue: scheme), components.user?.isEmpty == false else { return nil }
            return node(kind, url: url, name: name, host: host, port: components.port)
        case "vmess":
            if components.user?.isEmpty == false {
                return node(.vmess, url: url, name: name, host: host, port: components.port)
            }
            guard let payload = schemePayload(url), let data = decodedBase64(payload),
                  let value = try? JSONDecoder().decode(VmessMetadata.self, from: data) else { return nil }
            return node(.vmess, url: url, name: label(value.ps), host: value.add, port: value.port)
        case "ss":
            if components.user?.isEmpty == false {
                return node(.ss, url: url, name: name, host: host, port: components.port)
            }
            guard let payload = schemePayload(url), let data = decodedBase64(payload),
                  let value = String(data: data, encoding: .utf8), let lastAt = value.lastIndex(of: "@"),
                  let hostPort = URLComponents(string: "ssh://" + value[value.index(after: lastAt)...]) else { return nil }
            return node(.ss, url: url, name: name, host: hostPort.host, port: hostPort.port)
        default:
            return nil
        }
    }

    private static func node(_ kind: FermionSubscriptionNode.Kind, url: URL, name: String?, host: String?, port: Int?) -> FermionSubscriptionNode? {
        guard let host, !host.isEmpty, host.utf8.count <= 253,
              host.unicodeScalars.allSatisfy({ scalar in
                  scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || ".:-[]".unicodeScalars.contains(scalar))
              }), let port, (1 ... 65_535).contains(port) else { return nil }
        return FermionSubscriptionNode(kind: kind, name: name, host: host, port: port, url: url)
    }

    private static func schemePayload(_ url: URL) -> String? {
        guard let range = url.absoluteString.range(of: "://") else { return nil }
        return url.absoluteString[range.upperBound...].split(separator: "#", maxSplits: 1).first
            .flatMap { String($0).removingPercentEncoding }
    }

    private static func label(_ name: String?) -> String? {
        guard let name else { return nil }
        let cleaned = String(name.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }).trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : String(cleaned.prefix(64))
    }

    private static func decodedBase64(_ string: String) -> Data? {
        var value = string.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let remainder = value.utf8.count % 4
        if remainder == 1 { return nil }
        if remainder > 0 { value += String(repeating: "=", count: 4 - remainder) }
        return Data(base64Encoded: value)
    }

    private struct VmessMetadata: Decodable {
        let add: String
        let ps: String?
        let port: Int?

        enum CodingKeys: String, CodingKey { case add, ps, port }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            add = try container.decode(String.self, forKey: .add)
            ps = try? container.decode(String.self, forKey: .ps)
            port = (try? container.decode(Int.self, forKey: .port)) ?? (try? container.decode(String.self, forKey: .port)).flatMap(Int.init)
        }
    }
}
