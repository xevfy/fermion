import Foundation
import UIKit
import Security
import AccountContext
import AlertUI
import ItemListUI
import Display
import MtProtoKit
import PresentationDataUtils
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import UrlHandling

enum FermionProxySubscriptionConnectionStatus: Equatable {
    case waitingForNetwork
    case connecting
    case synchronizing
    case connected
    case proxyNotResponding

    init(_ status: ConnectionStatus, proxyHost: String) {
        func matches(_ address: String?) -> Bool {
            address?.caseInsensitiveCompare(proxyHost) == .orderedSame
        }
        switch status {
        case .waitingForNetwork:
            self = .waitingForNetwork
        case let .online(address) where matches(address):
            self = .connected
        case let .updating(address) where matches(address):
            self = .synchronizing
        case let .connecting(address, issues) where issues && matches(address):
            self = .proxyNotResponding
        default:
            self = .connecting
        }
    }
}

private struct SubscriptionRow: ItemListNodeEntry {
    enum Content: Equatable {
        case address(String, String, Bool)
        case detail(String)
        case action(String, Bool)
        case server(String, String, FermionSubscriptionNode)
    }

    let stableId: Int
    let section: ItemListSectionId
    let content: Content
    let action: (String) -> Void
    var submit: (() -> Void)? = nil

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.stableId == rhs.stableId && lhs.section == rhs.section && lhs.content == rhs.content
    }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.stableId < rhs.stableId }

    func item(presentationData data: ItemListPresentationData, arguments: Any) -> ListViewItem {
        switch content {
        case let .address(value, placeholder, enabled):
            return ItemListSingleLineInputItem(presentationData: data, systemStyle: .glass, title: NSAttributedString(string: ""),
                text: value, placeholder: placeholder, type: .regular(capitalization: false, autocorrection: false),
                returnKeyType: .go, spacing: 0, maxLength: 4_096, enabled: enabled, sectionId: section, textUpdated: action,
                action: { submit?() })
        case let .detail(text):
            return ItemListTextItem(presentationData: data, text: .plain(text), sectionId: section)
        case let .action(title, destructive):
            return ItemListActionItem(presentationData: data, systemStyle: .glass, title: title, kind: destructive ? .destructive : .generic,
                alignment: .natural, sectionId: section, style: .blocks, action: { action("") })
        case let .server(title, endpoint, _):
            return ItemListTextWithLabelItem(presentationData: data, label: title, text: endpoint, style: .blocks,
                labelColor: .accent, enabledEntityTypes: [], multiline: false, sectionId: section, action: { action("") })
        }
    }
}

private enum SubscriptionKeychain {
    static func address(account: String) -> String {
        var query = key(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    static func setAddress(_ value: String, account: String) -> Bool {
        let identity = key(account: account)
        if value.isEmpty {
            let code = SecItemDelete(identity as CFDictionary)
            return code == errSecSuccess || code == errSecItemNotFound
        }
        let data = Data(value.utf8)
        let code = SecItemUpdate(identity as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if code == errSecSuccess { return true }
        guard code == errSecItemNotFound else { return false }
        var attributes = identity
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess
    }

    private static func key(account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "Fermion.ProxySubscription",
         kSecAttrAccount as String: account]
    }
}

private final class SubscriptionState {
    enum Ping: Equatable {
        case checking
        case unreachable
        case tunnelRunning
        case milliseconds(Int)
    }

    struct Content: Equatable {
        var address: String
        var isLoading = false
        var error: FermionProxySubscriptionError?
        var nodes: [FermionSubscriptionNode] = []
        var proxies: [URL: ProxyServerSettings] = [:]
        var ping: [URL: Ping] = [:]
        var connecting = false
        var connectionError: FermionSubscriptionTunnelError?
    }

    private let context: AccountContext
    private let account: String
    private var task: Task<Void, Never>?
    private var timer: SwiftSignalKit.Timer?
    private var loadId = 0
    private var pingProbe: ProxyServersStatuses?
    private let pingDisposable = MetaDisposable()
    private let connectionDisposable = MetaDisposable()
    private var content: Content {
        didSet { updates.set(content) }
    }
    let updates: ValuePromise<Content>
    weak var controller: ItemListController?

    init(context: AccountContext) {
        self.context = context
        let account = String(context.account.peerId.toInt64())
        self.account = account
        let content = Content(address: SubscriptionKeychain.address(account: account))
        self.content = content
        self.updates = ValuePromise(content, ignoreRepeated: true)
    }

    deinit {
        task?.cancel()
        pingDisposable.dispose()
        connectionDisposable.dispose()
        timer?.invalidate()
    }

    func updateAddress(_ address: String) {
        if !content.connecting && content.address != address {
            stopPing()
            task?.cancel()
            timer?.invalidate()
            timer = nil
            loadId += 1
            content = Content(address: address)
        }
    }

    private func stopPing() {
        pingDisposable.set(nil)
        pingProbe = nil
        content.ping = content.ping.filter { $0.value != .checking }
    }

    func ping(_ proxy: ProxyServerSettings, node: URL) {
        guard !content.isLoading, !content.connecting, content.proxies[node] == proxy else { return }
        stopPing()
        content.ping[node] = .checking
        probe([proxy], timeoutSeconds: 12.0) { [weak self] statuses in
            self?.content.ping[node] = Self.latency(statuses[proxy]).map { .milliseconds(Int(($0 * 1_000).rounded())) } ?? .unreachable
        }
    }

    func pingEmbedded(_ node: FermionSubscriptionNode) {
        guard !content.isLoading, !content.connecting, content.nodes.contains(node) else { return }
        stopPing()
        content.ping[node.url] = .checking
        pingDisposable.set((FermionSubscriptionTunnel.shared.testLatency(link: node.url.absoluteString)
        |> deliverOnMainQueue).start(next: { [weak self] result in
            switch result {
            case let .success(milliseconds): self?.content.ping[node.url] = .milliseconds(milliseconds)
            case .failure(.unavailable): self?.content.ping[node.url] = .tunnelRunning
            case .failure: self?.content.ping[node.url] = .unreachable
            }
        }))
    }

    private static func latency(_ status: ProxyServerStatus?) -> Double? {
        guard case let .available(seconds) = status, seconds.isFinite, (0.0 ... 120.0).contains(seconds) else { return nil }
        return seconds
    }

    private func probe(_ proxies: [ProxyServerSettings], timeoutSeconds: Double,
                       completion: @escaping ([ProxyServerSettings: ProxyServerStatus]) -> Void) {
        let probe = ProxyServersStatuses(network: context.account.network, servers: .single(proxies))
        pingProbe = probe
        let statuses = probe.statuses()
        pingDisposable.set((statuses
        |> filter { values in proxies.allSatisfy { (values[$0] ?? .checking) != .checking } }
        |> take(1)
        |> timeout(timeoutSeconds, queue: .mainQueue(), alternate: statuses |> take(1))
        |> deliverOnMainQueue).start(next: { [weak self, weak probe] values in
            guard let self, let probe, self.pingProbe === probe else { return }
            self.pingProbe = nil
            self.pingDisposable.set(nil)
            completion(values)
        }))
    }

    func connectAutomatically() {
        guard !content.isLoading, !content.connecting, !content.nodes.isEmpty else { return }
        stopPing()
        content.connecting = true
        content.connectionError = nil
        var seen = Set<ProxyServerSettings>()
        let proxies = content.nodes.compactMap { content.proxies[$0.url] }.filter { seen.insert($0).inserted }
        probeNext(proxies[...])
    }

    private func probeNext(_ proxies: ArraySlice<ProxyServerSettings>) {
        guard !proxies.isEmpty else {
            let links = content.nodes.filter { !$0.kind.supportsTelegram }.map { $0.url.absoluteString }
            if links.isEmpty {
                content.connecting = false
                content.connectionError = content.proxies.isEmpty ? .invalidNodes : .unreachable
            } else {
                connectEmbedded(links)
            }
            return
        }
        let batch = Array(proxies.prefix(8))
        probe(batch, timeoutSeconds: 6.0) { [weak self] values in
            guard let self else { return }
            let best = batch.compactMap { server in Self.latency(values[server]).map { (server, $0) } }.min { $0.1 < $1.1 }
            if let best {
                self.enable(best.0)
            } else {
                self.probeNext(proxies.dropFirst(batch.count))
            }
        }
    }

    func connect(_ node: FermionSubscriptionNode) {
        guard !content.isLoading, !content.connecting, content.nodes.contains(node) else { return }
        stopPing()
        content.connecting = true
        content.connectionError = nil
        if let proxy = content.proxies[node.url] {
            enable(proxy)
        } else if !node.kind.supportsTelegram {
            connectEmbedded([node.url.absoluteString])
        } else {
            content.connecting = false
            content.connectionError = .invalidNodes
        }
    }

    private func connectEmbedded(_ links: [String]) {
        connectionDisposable.set((FermionSubscriptionTunnel.shared.connect(links: links, owner: account, network: context.account.network,
            accountManager: context.sharedContext.accountManager)
        |> deliverOnMainQueue).start(next: { [weak self] result in
            guard let self else { return }
            self.content.connecting = false
            if case let .failure(error) = result { self.content.connectionError = error }
        }))
    }

    private func enable(_ proxy: ProxyServerSettings) {
        connectionDisposable.set((updateProxySettingsInteractively(accountManager: context.sharedContext.accountManager, { settings in
            var settings = settings
            if !settings.servers.contains(proxy) { settings.servers.append(proxy) }
            settings.activeServer = proxy
            settings.enabled = true
            return settings
        }) |> deliverOnMainQueue).start(next: { [weak self] _ in
            self?.content.connecting = false
        }))
    }

    func disable(_ proxy: ProxyServerSettings) {
        guard !content.connecting else { return }
        _ = updateProxySettingsInteractively(accountManager: context.sharedContext.accountManager, { settings in
            guard settings.effectiveActiveServer == proxy else { return settings }
            var settings = settings
            settings.enabled = false
            return settings
        }).startStandalone()
    }

    func remove() {
        guard !content.connecting else { return }
        guard SubscriptionKeychain.setAddress("", account: account) else {
            content.error = .keychain
            return
        }
        FermionSubscriptionTunnel.shared.disconnect(owner: account, accountManager: context.sharedContext.accountManager)
        updateAddress("")
    }

    func open() {
        if !content.address.isEmpty { refresh() }
    }

    func submit() {
        MainActor.assumeIsolated {
            controller?.view.endEditing(true)
            refresh()
        }
    }

    private func refresh() {
        guard !content.isLoading, !content.connecting else { return }
        let address = content.address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard address.utf8.count <= 4_096, let url = URL(string: address),
              FermionProxySubscriptionLoader.isAllowed(url) else {
            content.error = .invalidURL
            return
        }
        guard SubscriptionKeychain.setAddress(address, account: account) else {
            content.error = .keychain
            return
        }
        if timer == nil {
            let timer = SwiftSignalKit.Timer(timeout: 900, repeat: true, completion: { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.controller?.viewIfLoaded?.window != nil else { return }
                    self.refresh()
                }
            }, queue: .mainQueue())
            self.timer = timer
            timer.start()
        }
        stopPing()
        loadId += 1
        let id = loadId
        content.isLoading = true
        content.address = address
        content.error = nil
        task = Task { [weak self] in
            let result: Result<[FermionSubscriptionNode], FermionProxySubscriptionError>
            do {
                result = .success(try await FermionProxySubscriptionLoader.load(url))
            } catch let error as FermionProxySubscriptionError {
                result = .failure(error)
            } catch {
                result = .failure(.network)
            }
            guard !Task.isCancelled else { return }
            Queue.mainQueue().async { [weak self] in
                guard let self, self.loadId == id else { return }
                switch result {
                case let .success(nodes):
                    let urls = Set(nodes.map(\.url))
                    let proxies = Dictionary(uniqueKeysWithValues: nodes.compactMap { node in
                        self.nativeProxy(for: node).map { (node.url, $0) }
                    })
                    self.content = Content(address: address, nodes: nodes, proxies: proxies,
                        ping: self.content.ping.filter { urls.contains($0.key) })
                case let .failure(error):
                    self.content.isLoading = false
                    self.content.error = error
                }
            }
        }
    }

    private func nativeProxy(for node: FermionSubscriptionNode) -> ProxyServerSettings? {
        guard node.kind.supportsTelegram else { return nil }
        var link = URLComponents()
        link.scheme = "https"
        link.host = "t.me"
        link.path = node.kind == .mtproto ? "/proxy" : "/socks"
        link.percentEncodedQuery = URLComponents(url: node.url, resolvingAgainstBaseURL: false)?.percentEncodedQuery
        guard let url = link.string, let proxy = UrlHandling.parseProxyUrl(sharedContext: context.sharedContext, url: url),
              proxy.host == node.host, proxy.port == Int32(node.port) else { return nil }
        if node.kind == .mtproto {
            guard let secret = proxy.secret, MTProxySecret.parseData(secret) != nil else { return nil }
            return ProxyServerSettings(host: proxy.host, port: proxy.port, connection: .mtp(secret: secret))
        }
        return ProxyServerSettings(host: proxy.host, port: proxy.port, connection: .socks5(username: proxy.username, password: proxy.password))
    }
}

func fermionProxySubscriptionController(context: AccountContext) -> ViewController {
    let state = SubscriptionState(context: context)
    let activeProxy = context.sharedContext.accountManager.sharedData(keys: [SharedDataKeys.proxySettings])
    |> map { $0.entries[SharedDataKeys.proxySettings]?.get(ProxySettings.self)?.effectiveActiveServer }
    |> distinctUntilChanged
    let connectionStatus = context.account.network.connectionStatus |> distinctUntilChanged
    let signal = combineLatest(queue: .mainQueue(), context.sharedContext.presentationData, state.updates.get(), activeProxy, connectionStatus)
    |> map { presentation, value, activeProxy, connectionStatus -> (ItemListControllerState, (ItemListNodeState, Any)) in
        let data = ItemListPresentationData(presentation)
        func tr(_ ru: String, _ en: String) -> String { presentation.strings.baseLanguageCode == "ru" ? ru : en }
        func alert(_ text: String) {
            state.controller?.present(textAlertController(context: context, title: nil, text: text,
                actions: [TextAlertAction(type: .defaultAction, title: presentation.strings.Common_OK, action: {})]), in: .window(.root))
        }
        var rows = [
            SubscriptionRow(stableId: 0, section: 0, content: .address(value.address, tr("HTTPS-адрес подписки", "HTTPS subscription URL"), !value.connecting), action: state.updateAddress, submit: { state.submit() }),
            SubscriptionRow(stableId: 1, section: 0, content: .detail(tr(
                "При загрузке Fermion передаёт провайдеру ID устройства (HWID). Подключение используется для соединений Telegram.",
                "Fermion sends a device ID (HWID) to the provider when loading. The connection is used for Telegram traffic."
            )), action: { _ in }),
            SubscriptionRow(stableId: 2, section: 0, content: .action(value.isLoading ? tr("Загрузка…", "Loading…") : tr("Загрузить", "Load subscription"), false), action: { _ in state.submit() })
        ]
        if let error = value.error {
            let message: String
            switch error {
            case .invalidURL:
                message = tr("Вставь HTTPS-ссылку на подписку.", "Enter an HTTPS subscription URL.")
            case .keychain:
                message = tr("Не удалось открыть связку ключей. Разблокируй устройство и попробуй ещё раз.", "Couldn’t access Keychain. Unlock your device and try again.")
            case .network, .invalidResponse:
                message = tr("Не удалось получить ответ от провайдера.", "Couldn’t get a response from the provider.")
            case let .httpStatus(status):
                message = tr("Сервер ответил HTTP \(status). Проверь ссылку и статус подписки.", "The server returned HTTP \(status). Check the link and subscription status.")
            case .hwidRequired:
                message = tr("Провайдер не принял HWID. Попробуй прямую ссылку на подписку.", "The provider didn’t accept the HWID. Try the direct subscription URL.")
            case .deviceLimit:
                message = tr("Все слоты устройств заняты. Освободи слот у провайдера и обнови подписку.", "All device slots are in use. Free one with your provider and reload the subscription.")
            case .tooLarge:
                message = tr("Список серверов слишком большой.", "The server list is too large.")
            case .empty:
                message = tr("Список пуст или провайдер вернул неподдерживаемый формат.", "The list is empty or the provider returned an unsupported format.")
            }
            rows.append(SubscriptionRow(stableId: 3, section: 0, content: .detail(message), action: { _ in }))
        }
        if !value.address.isEmpty {
            rows.append(SubscriptionRow(stableId: 4, section: 0, content: .action(tr("Удалить подписку", "Remove subscription"), true), action: { _ in state.remove() }))
        }
        if value.connecting {
            rows.append(SubscriptionRow(stableId: 5, section: 0, content: .detail(tr("Проверяем подключение…", "Checking connection…")), action: { _ in }))
        } else if !value.nodes.isEmpty && !value.isLoading {
            rows.append(SubscriptionRow(stableId: 5, section: 0, content: .action(tr("Автоподключение", "Auto-connect"), false),
                                        action: { _ in state.connectAutomatically() }))
        }
        if let error = value.connectionError {
            let message: String
            switch error {
            case .invalidNodes:
                message = tr("В подписке нет подходящих настроек прокси.", "The subscription has no usable proxy settings.")
            case .unavailable:
                message = tr("Не удалось запустить прокси на устройстве.", "Couldn’t start a proxy on this device.")
            case .unreachable:
                message = tr("Telegram не ответил через проверенные серверы.", "Telegram didn’t respond through the tested servers.")
            case .storage:
                message = tr("Не удалось сохранить подключение в связке ключей.", "Couldn’t save the connection in Keychain.")
            }
            rows.append(SubscriptionRow(stableId: 6, section: 0, content: .detail(message), action: { _ in }))
        }
        if let activeProxy, FermionSubscriptionTunnel.isManaged(activeProxy) || value.proxies.values.contains(activeProxy) {
            let status: String
            switch FermionProxySubscriptionConnectionStatus(connectionStatus, proxyHost: activeProxy.host) {
            case .waitingForNetwork:
                status = tr("Ожидание сети…", "Waiting for network…")
            case .connecting:
                status = tr("Telegram подключается через прокси…", "Telegram is connecting through the proxy…")
            case .synchronizing:
                status = tr("Telegram синхронизируется через прокси…", "Telegram is syncing through the proxy…")
            case .connected:
                status = tr("Telegram подключён через прокси.", "Telegram is connected through the proxy.")
            case .proxyNotResponding:
                status = tr("Прокси не отвечает.", "The proxy isn’t responding.")
            }
            rows.append(SubscriptionRow(stableId: 7, section: 0, content: .detail(status), action: { _ in }))
            rows.append(SubscriptionRow(stableId: 8, section: 0, content: .action(tr("Отключить прокси", "Disconnect proxy"), false),
                                        action: { _ in state.disable(activeProxy) }))
        }
        for (index, node) in value.nodes.enumerated() {
            let title = [node.kind.rawValue.uppercased(), node.name].compactMap { $0 }.joined(separator: " · ")
            let endpoint = node.endpoint
            let proxy = value.proxies[node.url]
            let status: String
            switch value.ping[node.url] {
            case .checking:
                status = tr("Проверка…", "Checking…")
            case .unreachable:
                status = tr("Недоступен", "Unreachable")
            case .tunnelRunning:
                status = tr("Отключи туннель для замера", "Disconnect tunnel to test")
            case let .milliseconds(value):
                status = String(value) + " " + tr("мс", "ms")
            case nil:
                status = proxy != nil && proxy == activeProxy ? tr("Включён", "Enabled") : ""
            }
            let subtitle = status.isEmpty ? endpoint : endpoint + " · " + status
            rows.append(SubscriptionRow(stableId: index + 10, section: 1, content: .server(title, subtitle, node), action: { _ in
                guard !value.isLoading, !value.connecting else { return }
                var actions = [TextAlertAction(type: .genericAction, title: tr("Скопировать ссылку", "Copy link"), action: {
                    UIPasteboard.general.setItems([["public.utf8-plain-text": node.url.absoluteString]], options: [.localOnly: true])
                    alert(tr("Ссылка скопирована.", "Link copied."))
                })]
                if let proxy {
                    actions.append(TextAlertAction(type: .genericAction, title: tr("Проверить пинг", "Test latency"), action: {
                        state.ping(proxy, node: node.url)
                    }))
                } else if !node.kind.supportsTelegram {
                    actions.append(TextAlertAction(type: .genericAction, title: tr("Проверить пинг", "Test latency"), action: {
                        state.pingEmbedded(node)
                    }))
                    actions.append(TextAlertAction(type: .genericAction, title: tr("Поделиться конфигурацией…", "Share configuration…"), action: {
                        guard let source = state.controller, source.isNodeLoaded, source.view.window != nil else { return }
                        let share = UIActivityViewController(activityItems: [node.url.absoluteString], applicationActivities: nil)
                        share.popoverPresentationController?.sourceView = source.view
                        let center = source.view.bounds
                        share.popoverPresentationController?.sourceRect = CGRect(x: center.midX, y: center.midY, width: 1, height: 1)
                        context.sharedContext.mainWindow?.presentNative(share)
                    }))
                }
                actions.append(TextAlertAction(type: .genericAction, title: presentation.strings.Common_Cancel, action: {}))
                actions.append(TextAlertAction(type: .defaultAction, title: tr("Подключить", "Connect"), action: { state.connect(node) }))
                let confirm = textAlertController(context: context, title: tr("Подключить прокси?", "Connect to the proxy?"),
                    text: endpoint, actions: actions, actionLayout: .vertical)
                state.controller?.present(confirm, in: .window(.root))
            }))
        }
        let view = ItemListControllerState(presentationData: data, title: .text(tr("Прокси-подписка", "Proxy subscription")),
            leftNavigationButton: nil, rightNavigationButton: nil,
            backNavigationButton: ItemListBackButton(title: presentation.strings.Common_Back))
        return (view, (ItemListNodeState(presentationData: data, entries: rows, style: .blocks, animateChanges: false), ()))
    }
    let controller = ItemListController(context: context, state: signal)
    state.controller = controller
    state.open()
    return controller
}
