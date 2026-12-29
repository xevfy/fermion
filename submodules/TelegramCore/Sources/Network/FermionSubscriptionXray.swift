import Foundation
import LibXray

enum FermionSubscriptionXray {
    static let protocols: Set<String> = ["vless", "vmess", "trojan", "shadowsocks"]

    static func invoke(_ method: String, payload: [String: Any] = [:]) -> [String: Any]? {
        guard let request = try? JSONSerialization.data(withJSONObject: ["apiVersion": 3, "method": method, "payload": payload]) else { return nil }
        var buffer = Array(String(decoding: request, as: UTF8.self).utf8CString)
        guard let response = buffer.withUnsafeMutableBufferPointer({ CGoInvoke($0.baseAddress) }) else { return nil }
        defer { CGoFree(response) }
        guard let value = try? JSONSerialization.jsonObject(with: Data(String(cString: response).utf8)) as? [String: Any],
              value["success"] as? Bool == true else { return nil }
        return value["data"] as? [String: Any] ?? [:]
    }

    static func outbounds(links: [String]) -> [[String: Any]] {
        let links = links.compactMap(normalizedLink)
        guard !links.isEmpty, let data = invoke("convertShareLinksToXrayJson", payload: ["text": links.joined(separator: "\n")]),
              let outbounds = data["outbounds"] as? [[String: Any]] else { return [] }
        return outbounds.filter { outbound in
            guard let kind = outbound["protocol"] as? String, protocols.contains(kind) else { return false }
            let stream = outbound["streamSettings"] as? [String: Any]
            let tls = stream?["tlsSettings"] as? [String: Any]
            return tls?["allowInsecure"] as? Bool != true
        }
    }

    private static func normalizedLink(_ link: String) -> String? {
        let prefix = "vmess://"
        guard link.lowercased().hasPrefix(prefix), URLComponents(string: link)?.user == nil else { return link }

        // Providers still publish the legacy VMess QR format even for AEAD accounts.
        let payload = link.dropFirst(prefix.count).split(separator: "#", maxSplits: 1).first ?? ""
        var base64 = payload.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.utf8.count % 4) % 4)
        guard let data = Data(base64Encoded: base64), let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let host = fields["add"] as? String, !host.isEmpty,
              let id = (fields["id"] as? String).flatMap(UUID.init(uuidString:)) else { return nil }
        func number(_ key: String) -> Int? {
            if let value = fields[key] as? String { return Int(value) }
            return fields[key] as? Int
        }
        guard let port = number("port"), (1 ... 65_535).contains(port), fields["aid"] == nil || number("aid") == 0 else { return nil }
        let type = (fields["net"] as? String)?.lowercased() ?? "tcp"
        let header = (fields["type"] as? String)?.lowercased() ?? "none"
        let security = (fields["tls"] as? String)?.lowercased() ?? ""
        guard ["tcp", "raw", "ws", "grpc", "httpupgrade", "xhttp"].contains(type),
              ["", "none", "tls", "reality"].contains(security),
              !["tcp", "raw"].contains(type) || ["", "none"].contains(header) else { return nil }
        var parts = URLComponents()
        parts.scheme = "vmess"
        parts.user = id.uuidString.lowercased()
        parts.host = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        parts.port = port
        parts.fragment = fields["ps"] as? String
        var query = [URLQueryItem(name: "type", value: type), URLQueryItem(name: "security", value: security.isEmpty ? "none" : security)]
        func copy(_ oldKey: String, as key: String) {
            if let value = fields[oldKey] as? String, !value.isEmpty {
                query.append(URLQueryItem(name: key, value: value))
            }
        }
        copy("scy", as: "encryption")
        for key in ["sni", "alpn", "fp", "pbk", "sid", "spx"] { copy(key, as: key) }
        if type == "grpc" {
            copy("path", as: "serviceName")
            copy("host", as: "authority")
            if ["gun", "multi"].contains(header) { query.append(URLQueryItem(name: "mode", value: header)) }
        } else if ["ws", "httpupgrade", "xhttp"].contains(type) {
            copy("host", as: "host")
            copy("path", as: "path")
        }
        parts.queryItems = query
        return parts.string
    }

    static func latency(outbound: [String: Any], url: String = "https://web.telegram.org/") -> Int? {
        guard let config = try? JSONSerialization.data(withJSONObject: ["outbounds": [outbound]]),
              let response = invoke("pingBatch", payload: [
                  "configs": [["xrayJson": String(decoding: config, as: UTF8.self)]],
                  "timeout": 5,
                  "url": url
              ]),
              let result = (response["results"] as? [[String: Any]])?.first,
              result["success"] as? Bool == true,
              let delay = result["delay"] as? Int, (0 ... 120_000).contains(delay) else { return nil }
        return delay
    }

    static func config(outbounds: [[String: Any]], port: Int32, username: String, password: String) -> String? {
        guard !outbounds.isEmpty else { return nil }
        let routes = outbounds.enumerated().map { index, outbound -> [String: Any] in
            var outbound = outbound
            outbound["tag"] = "fermion-node-\(index)"
            return outbound
        }
        let inbound: [String: Any] = [
            "listen": "127.0.0.1", "port": port, "protocol": "socks", "tag": "telegram",
            "settings": ["auth": "password", "accounts": [["user": username, "pass": password]], "udp": false]
        ]
        var config: [String: Any] = ["log": ["loglevel": "none"], "inbounds": [inbound], "outbounds": routes]
        if routes.count > 1 {
            config["observatory"] = ["subjectSelector": ["fermion-node-"], "probeUrl": "https://web.telegram.org/",
                "probeInterval": "60s", "enableConcurrency": true]
            config["routing"] = [
                "balancers": [["tag": "best", "selector": ["fermion-node-"], "strategy": ["type": "leastPing"], "fallbackTag": "fermion-node-0"]],
                "rules": [["type": "field", "inboundTag": ["telegram"], "balancerTag": "best"]]
            ]
        }
        guard let data = try? JSONSerialization.data(withJSONObject: config) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}
