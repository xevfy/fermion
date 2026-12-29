import Foundation
import Network
import Postbox
import SwiftSignalKit

extension FermionProxyRule {
    func apply(to settings: ProxySettings) -> ProxySettings {
        var settings = settings
        switch self {
        case .keep: break
        case .selected:
            if settings.activeServer != nil { settings.enabled = true }
        case .direct:
            settings.enabled = false
        }
        return settings
    }
}

public func monitorFermionProxyRules(accountManager: AccountManager<TelegramAccountManagerTypes>) -> Disposable {
    let settings = FermionSettings.shared
    let path = Signal<FermionProxyRuleNetwork?, NoError> { subscriber in
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { path in
            let network: FermionProxyRuleNetwork?
            if path.status != .satisfied {
                network = nil
            } else if path.usesInterfaceType(.other), path.availableInterfaces.contains(where: {
                $0.type == .other && ["utun", "ipsec", "ppp"].contains(where: $0.name.hasPrefix)
            }) {
                network = .vpn
            } else if path.usesInterfaceType(.wifi) {
                network = .wifi
            } else if path.usesInterfaceType(.cellular) {
                network = .cellular
            } else {
                network = nil
            }
            subscriber.putNext(network)
        }
        monitor.start(queue: DispatchQueue(label: "FermionProxyNetworkRules"))
        return ActionDisposable { monitor.cancel() }
    }
    let rules = combineLatest(settings.signal(.wifiProxyRule), settings.signal(.cellularProxyRule), settings.signal(.vpnProxyRule))
    let configuredPath = rules
    |> map { wifi, cellular, vpn in wifi != 0 || cellular != 0 || vpn != 0 }
    |> distinctUntilChanged
    |> mapToSignal { enabled -> Signal<FermionProxyRuleNetwork?, NoError> in enabled ? path : .single(nil) }
    let lastNetwork = Atomic<FermionProxyRuleNetwork?>(value: nil)

    return (combineLatest(configuredPath |> distinctUntilChanged, rules)
    |> map { network, _ -> (FermionProxyRuleNetwork?, FermionProxyRule) in
        let _ = lastNetwork.swap(network)
        return (network, network.flatMap { FermionProxyRule(rawValue: settings.value($0.preference)) } ?? .keep)
    }
    |> distinctUntilChanged(isEqual: { $0 == $1 })
    |> mapToSignal { network, rule -> Signal<Void, NoError> in
        guard let network, rule != .keep else { return .complete() }
        return .single(())
        |> delay(0.5, queue: .mainQueue())
        |> mapToSignal {
            updateProxySettingsInteractively(accountManager: accountManager, { current in
                guard lastNetwork.with({ $0 }) == network, settings.value(network.preference) == rule.rawValue else { return current }
                return rule.apply(to: current)
            })
            |> map { _ in () }
        }
    }).start()
}
