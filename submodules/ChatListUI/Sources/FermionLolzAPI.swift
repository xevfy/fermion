import Foundation
import Security

enum FermionLolzToken {
    private static let key: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "Fermion.Lolz",
        kSecAttrAccount as String: "forum"
    ]

    static func load() -> String? {
        var query = key
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func store(_ token: String) throws {
        let data = Data(token.utf8)
        var status = SecItemUpdate(key as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = key
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw FermionLolzAPI.Failure.storage }
    }

    // This is a UI hint only. The API remains responsible for authorization.
    static func declaredScopes(_ token: String) -> Set<String>? {
        let segments = token.split(separator: ".", omittingEmptySubsequences: false)
        guard segments.count == 3, segments[1].count <= 8192 else { return nil }
        var encoded = String(segments[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        encoded += String(repeating: "=", count: (4 - encoded.count % 4) % 4)
        guard let data = Data(base64Encoded: encoded),
              let claims = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let scope = claims["scope"] as? String else { return nil }
        return Set(scope.split(whereSeparator: \.isWhitespace).map(String.init))
    }

    static func remove() throws {
        let status = SecItemDelete(key as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw FermionLolzAPI.Failure.storage }
    }
}

final class FermionLolzAPI {
    enum Failure: Error {
        case access
        case rateLimited
        case response(Int)
        case storage
    }

    struct PageLinks: Decodable {
        let page: Int
        let pages: Int
        var hasMore: Bool { page < pages }
    }

    struct Profile: Decodable {
        struct Links: Decodable {
            let permalink: String?
            let avatarBig: String?
            let avatar: String?
        }

        let username: String
        let usernameHtml: String?
        let customTitle: String?
        let userTitle: String?
        let userMessageCount: Int?
        let userReactionScore: Int?
        let userIsVerified: Bool?
        let links: Links?
    }

    private struct ProfileResponse: Decodable {
        let user: Profile
    }

    struct Conversation: Decodable {
        struct Participant: Decodable { let username: String? }
        let conversationId: Int64
        let conversationTitle: String
        let isUnread: Int
        let isStarred: Int
        let conversationIsOpen: Bool
        let recipient: Participant?
        var title: String {
            if !conversationTitle.isEmpty { return conversationTitle }
            return recipient?.username ?? "#\(conversationId)"
        }
    }

    struct Message: Decodable {
        let messageId: Int64
        let creatorUsername: String
        let messageCreateDate: Int64
        let messageBodyPlainText: String
    }

    struct ConversationsPage: Decodable {
        let conversations: [Conversation]
        let links: PageLinks
    }

    struct MessagesPage: Decodable {
        let messages: [Message]
        let links: PageLinks
    }

    private struct SentMessage: Decodable { let message: Message }
    private struct OutgoingMessage: Encodable { let messageBody: String }

    private final class RedirectPolicy: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 20
        return URLSession(configuration: config, delegate: RedirectPolicy(), delegateQueue: nil)
    }()

    private let token: String

    init(token: String) { self.token = token }

    var allowsPosting: Bool { FermionLolzToken.declaredScopes(token)?.contains("post") != false }

    var usesCurrentToken: Bool { FermionLolzToken.load() == token }

    func profile() async throws -> Profile {
        let response: ProfileResponse = try await decode("/users/me")
        return response.user
    }

    static func avatarData(from url: URL) async throws -> Data {
        guard url.scheme == "https", let host = url.host?.lowercased(),
              ["lolz.team", "lolz.live", "zelenka.guru", "nztcdn.com"].contains(where: { host == $0 || host.hasSuffix("." + $0) }) else {
            throw Failure.response(0)
        }
        let (data, response) = try await session.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              response.mimeType?.hasPrefix("image/") == true, data.count <= 4_000_000 else {
            throw Failure.response(0)
        }
        return data
    }

    func conversations(page: Int = 1) async throws -> ConversationsPage {
        try await decode("/conversations", query: [.init(name: "page", value: String(page)), .init(name: "limit", value: "30")])
    }

    func messages(id: Int64, page: Int = 1) async throws -> MessagesPage {
        try await decode("/conversations/\(id)/messages", query: [
            .init(name: "page", value: String(page)), .init(name: "limit", value: "30"), .init(name: "order", value: "natural_reverse")
        ])
    }

    func send(id: Int64, text: String) async throws -> Message {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let body = try encoder.encode(OutgoingMessage(messageBody: text))
        let sent: SentMessage = try await decode("/conversations/\(id)/messages", method: "POST", body: body)
        return sent.message
    }

    func markRead(id: Int64) async throws {
        _ = try await request("/conversations/\(id)/read", method: "POST")
    }

    private func decode<T: Decodable>(_ path: String, query: [URLQueryItem] = [], method: String = "GET", body: Data? = nil) async throws -> T {
        let data = try await request(path, query: query, method: method, body: body)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(T.self, from: data)
    }

    private func request(_ path: String, query: [URLQueryItem] = [], method: String, body: Data? = nil) async throws -> Data {
        var url = URLComponents()
        url.scheme = "https"
        url.host = "api.lolz.team"
        url.path = path
        if !query.isEmpty { url.queryItems = query }
        guard let endpoint = url.url else { throw Failure.response(0) }
        var request = URLRequest(url: endpoint)
        request.httpMethod = method
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await Self.session.data(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw Failure.response(0) }
        switch status {
        case 200..<300: return data
        case 401, 403: throw Failure.access
        case 429: throw Failure.rateLimited
        default: throw Failure.response(status)
        }
    }
}
