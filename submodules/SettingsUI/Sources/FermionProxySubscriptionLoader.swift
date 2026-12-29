import Foundation
import Security

enum FermionProxySubscriptionError: Error, Equatable {
    case invalidURL
    case keychain
    case network
    case invalidResponse
    case httpStatus(Int)
    case hwidRequired
    case deviceLimit
    case tooLarge
    case empty
}

enum FermionProxySubscriptionLoader {
    private final class RedirectPolicy: NSObject, URLSessionTaskDelegate {
        let provider: String
        let deviceHeaders: [String: String]

        init(provider: String, deviceHeaders: [String: String]) {
            self.provider = provider
            self.deviceHeaders = deviceHeaders
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(FermionProxySubscriptionLoader.redirectRequest(request, provider: provider, deviceHeaders: deviceHeaders))
        }
    }

    static func isAllowed(_ url: URL) -> Bool {
        provider(for: url) != nil
    }

    static func provider(for url: URL) -> String? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https", let host = url.host?.lowercased(), !host.isEmpty,
              components.user == nil, components.password == nil, components.fragment == nil else { return nil }
        return "\(host):\(components.port ?? 443)"
    }

    static func redirectRequest(_ request: URLRequest, provider: String, deviceHeaders: [String: String]) -> URLRequest? {
        guard let url = request.url, let destination = self.provider(for: url) else { return nil }
        var request = request
        for (header, value) in deviceHeaders {
            request.setValue(destination == provider ? value : nil, forHTTPHeaderField: header)
        }
        return request
    }

    static func validateResponse(_ response: HTTPURLResponse) throws {
        guard let url = response.url, isAllowed(url) else { throw FermionProxySubscriptionError.invalidResponse }
        func flag(_ field: String) -> Bool {
            let value = response.value(forHTTPHeaderField: field)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return value == "true" || value == "1"
        }
        // Some panels also send x-hwid-limit when the request has no HWID.
        if flag("x-hwid-not-supported") { throw FermionProxySubscriptionError.hwidRequired }
        if flag("x-hwid-max-devices-reached") || flag("x-hwid-limit") { throw FermionProxySubscriptionError.deviceLimit }
        guard (200 ..< 300).contains(response.statusCode) else { throw FermionProxySubscriptionError.httpStatus(response.statusCode) }
    }

    private static func deviceID(provider: String) throws -> String {
        let identity: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "Fermion.ProxySubscription.DeviceID", kSecAttrAccount as String: provider]
        var query = identity
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        func read() -> (OSStatus, UUID?) {
            var item: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &item)
            let id = (item as? Data).flatMap { String(data: $0, encoding: .utf8) }.flatMap(UUID.init(uuidString:))
            return (status, id)
        }
        let (status, existing) = read()
        if status == errSecSuccess, let existing { return existing.uuidString }
        guard status == errSecItemNotFound else { throw FermionProxySubscriptionError.keychain }

        let id = UUID().uuidString
        var attributes = identity
        attributes[kSecValueData as String] = Data(id.utf8)
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        switch SecItemAdd(attributes as CFDictionary, nil) {
        case errSecSuccess:
            return id
        case errSecDuplicateItem:
            let (status, existing) = read()
            if status == errSecSuccess, let existing { return existing.uuidString }
        default:
            break
        }
        throw FermionProxySubscriptionError.keychain
    }

    static func load(_ url: URL) async throws -> [FermionSubscriptionNode] {
        guard let provider = provider(for: url) else { throw FermionProxySubscriptionError.invalidURL }
        try Task.checkCancellation()
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let deviceHeaders = ["x-hwid": try deviceID(provider: provider), "x-device-os": "iOS",
            "x-ver-os": "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"]
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 25
        let session = URLSession(configuration: configuration, delegate: RedirectPolicy(provider: provider, deviceHeaders: deviceHeaders), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.setValue("text/plain, application/octet-stream", forHTTPHeaderField: "Accept")
        let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        request.setValue(appVersion.map { "Fermion/\($0)" } ?? "Fermion", forHTTPHeaderField: "User-Agent")
        for (header, value) in deviceHeaders {
            request.setValue(value, forHTTPHeaderField: header)
        }
        let (bytes, response) = try await session.bytes(for: request)
        guard let response = response as? HTTPURLResponse else { throw FermionProxySubscriptionError.invalidResponse }
        try validateResponse(response)
        let limit = FermionProxySubscriptionParser.maximumInput
        guard response.expectedContentLength <= Int64(limit) else { throw FermionProxySubscriptionError.tooLarge }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw FermionProxySubscriptionError.tooLarge }
            data.append(byte)
        }
        let nodes = FermionProxySubscriptionParser.parse(data)
        guard !nodes.isEmpty else { throw FermionProxySubscriptionError.empty }
        return nodes
    }
}
