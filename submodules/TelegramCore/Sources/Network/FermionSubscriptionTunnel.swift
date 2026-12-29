import Foundation
import Postbox
import Security
import SwiftSignalKit

public enum FermionSubscriptionTunnelError: Error, Equatable {
    case invalidNodes
    case unavailable
    case unreachable
    case storage
}

func fermionVerifySubscriptionProxy(attempt: @escaping () -> Signal<Bool, NoError>, retryDelays: [Double], queue: Queue) -> Signal<Bool, NoError> {
    func verify(_ delays: ArraySlice<Double>) -> Signal<Bool, NoError> {
        return attempt()
        |> mapToSignal { reachable -> Signal<Bool, NoError> in
            guard !reachable, let pause = delays.first else { return .single(reachable) }
            return (Signal<Void, NoError>.single(()) |> delay(pause, queue: queue))
            |> mapToSignal { verify(delays.dropFirst()) }
        }
    }
    return verify(retryDelays[...])
}

public final class FermionSubscriptionTunnel: @unchecked Sendable {
    public static let shared = FermionSubscriptionTunnel()
    private static let usernamePrefix = "fermion-subscription-"

    private struct Profile: Codable, Equatable {
        let owner: String
        let port: Int32
        let username: String
        let password: String
        let configuration: String

        var proxy: ProxyServerSettings {
            ProxyServerSettings(host: "127.0.0.1", port: port, connection: .socks5(username: username, password: password))
        }
    }

    private let queue = Queue(name: "FermionSubscriptionTunnel")
    private let verification = MetaDisposable()
    private var running: Profile?
    private var configuring = false

    private init() {}

    public static func isManaged(_ server: ProxyServerSettings) -> Bool {
        guard server.host == "127.0.0.1", case let .socks5(username?, password?) = server.connection else { return false }
        return username.hasPrefix(usernamePrefix) && !password.isEmpty
    }

    func restoreIfSelected(_ proxy: ProxyServerSettings?) {
        guard let proxy, Self.isManaged(proxy) else { return }
        queue.sync {
            guard !self.configuring, self.running?.proxy != proxy, let profile = Self.savedProfile(), profile.proxy == proxy else { return }
            _ = self.replace(with: profile)
        }
    }

    func selectionChanged(_ proxy: ProxyServerSettings?) {
        if let proxy, Self.isManaged(proxy) {
            restoreIfSelected(proxy)
        } else {
            queue.async {
                if !self.configuring { self.stop() }
            }
        }
    }

    public func disconnect(owner: String, accountManager: AccountManager<TelegramAccountManagerTypes>) {
        queue.async {
            guard let saved = Self.savedProfile(), saved.owner == owner else { return }
            _ = updateProxySettingsInteractively(accountManager: accountManager, { settings in
                var settings = settings
                if settings.activeServer == saved.proxy {
                    settings.activeServer = nil
                    settings.enabled = false
                }
                settings.servers.removeAll { $0 == saved.proxy }
                return settings
            }).startStandalone()
            _ = SecItemDelete(Self.keychainIdentity as CFDictionary)
        }
    }

    public func connect(links: [String], owner: String, network: Network, accountManager: AccountManager<TelegramAccountManagerTypes>)
        -> Signal<Result<ProxyServerSettings, FermionSubscriptionTunnelError>, NoError> {
        Signal { subscriber in
            self.queue.async {
                func finish(_ result: Result<ProxyServerSettings, FermionSubscriptionTunnelError>) {
                    subscriber.putNext(result)
                    subscriber.putCompletion()
                }
                guard !self.configuring else { finish(.failure(.unavailable)); return }
                let routes = Array(FermionSubscriptionXray.outbounds(links: Array(links.prefix(32))).prefix(8))
                guard !routes.isEmpty else { finish(.failure(.invalidNodes)); return }
                let username = Self.usernamePrefix + UUID().uuidString
                let password = UUID().uuidString + UUID().uuidString
                guard let port = (FermionSubscriptionXray.invoke("getFreePorts", payload: ["count": 1])?["ports"] as? [Int32])?.first,
                      (1 ... 65_535).contains(port),
                      let config = FermionSubscriptionXray.config(outbounds: routes, port: port, username: username, password: password) else {
                    finish(.failure(.unavailable))
                    return
                }
                let profile = Profile(owner: owner, port: port, username: username, password: password, configuration: config)
                let previous = self.running
                guard self.replace(with: profile) else { finish(.failure(.unavailable)); return }
                self.configuring = true
                let verification = fermionVerifySubscriptionProxy(attempt: {
                    self.probe(profile.proxy, network: network)
                }, retryDelays: [1.0, 3.0], queue: self.queue)
                self.verification.set((verification |> deliverOn(self.queue)).start(next: { reachable in
                    self.verification.set(nil)
                    self.configuring = false
                    guard reachable else {
                        self.revert(to: previous)
                        finish(.failure(.unreachable))
                        return
                    }
                    guard Self.save(profile) else {
                        self.revert(to: previous)
                        finish(.failure(.storage))
                        return
                    }
                    _ = updateProxySettingsInteractively(accountManager: accountManager, { settings in
                        var settings = settings
                        settings.servers.removeAll(where: Self.isManaged)
                        settings.servers.append(profile.proxy)
                        settings.activeServer = profile.proxy
                        settings.enabled = true
                        return settings
                    }).startStandalone(next: { _ in finish(.success(profile.proxy)) })
                }))
            }
            return EmptyDisposable
        }
    }

    public func testLatency(link: String) -> Signal<Result<Int, FermionSubscriptionTunnelError>, NoError> {
        return Signal { subscriber in
            let cancelled = Atomic(value: false)
            self.queue.async {
                guard !cancelled.with({ $0 }) else { return }
                let result: Result<Int, FermionSubscriptionTunnelError>
                // A temporary Xray core shares process-wide state with the running core.
                if self.running != nil || self.configuring {
                    result = .failure(.unavailable)
                } else if let outbound = FermionSubscriptionXray.outbounds(links: [link]).first {
                    result = FermionSubscriptionXray.latency(outbound: outbound).map { .success($0) } ?? .failure(.unreachable)
                } else {
                    result = .failure(.invalidNodes)
                }
                subscriber.putNext(result)
                subscriber.putCompletion()
            }
            return ActionDisposable { _ = cancelled.swap(true) }
        }
    }

    private func probe(_ proxy: ProxyServerSettings, network: Network) -> Signal<Bool, NoError> {
        return Signal { subscriber in
            let probe = ProxyServersStatuses(network: network, servers: .single([proxy]))
            let disposable = (probe.statuses()
            |> map { statuses -> Bool? in
                switch statuses[proxy] {
                case let .available(seconds): return seconds.isFinite && seconds >= 0.0
                case .notAvailable: return false
                case .checking, nil: return nil
                }
            }
            |> filter { $0 != nil }
            |> take(1)
            |> timeout(5.0, queue: self.queue, alternate: .single(false))).start(next: { value in
                subscriber.putNext(value ?? false)
            }, completed: subscriber.putCompletion)
            return ActionDisposable {
                disposable.dispose()
                withExtendedLifetime(probe) {}
            }
        }
    }

    private func replace(with profile: Profile) -> Bool {
        let previous = running
        stop()
        if start(profile) { return true }
        if let previous { _ = start(previous) }
        return false
    }

    private func revert(to profile: Profile?) {
        stop()
        if let profile { _ = start(profile) }
    }

    private func start(_ profile: Profile) -> Bool {
        guard FermionSubscriptionXray.invoke("runXray", payload: ["xrayJson": profile.configuration]) != nil else { return false }
        running = profile
        return true
    }

    private func stop() {
        guard running != nil else { return }
        _ = FermionSubscriptionXray.invoke("stopXray")
        running = nil
    }

    private static let keychainIdentity: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "Fermion.ProxySubscription.Tunnel",
        kSecAttrAccount as String: "active"
    ]

    private static func savedProfile() -> Profile? {
        var query = keychainIdentity
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(Profile.self, from: data)
    }

    private static func save(_ profile: Profile) -> Bool {
        guard let data = try? JSONEncoder().encode(profile) else { return false }
        let status = SecItemUpdate(keychainIdentity as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        var attributes = keychainIdentity
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess
    }
}
