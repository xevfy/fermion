import Foundation
import TelegramApi
import Postbox
import SwiftSignalKit
import MtProtoKit

private typealias SignalKitTimer = SwiftSignalKit.Timer


private final class AccountPresenceManagerImpl {
    private let queue: Queue
    private let network: Network
    let isPerformingUpdate = ValuePromise<Bool>(false, ignoreRepeated: true)
    
    private var shouldKeepOnlinePresenceDisposable: Disposable?
    private let currentRequestDisposable = MetaDisposable()
    private var onlineTimer: SignalKitTimer?
    
    private var wasOnline: Bool = false
    private var sendCooldown: SignalKitTimer?
    private var pendingOffline = false
    private var autoOfflineDisposable: Disposable?
    
    init(queue: Queue, shouldKeepOnlinePresence: Signal<Bool, NoError>, network: Network) {
        self.queue = queue
        self.network = network
        
        self.autoOfflineDisposable = (FermionSettings.shared.changes
        |> map { FermionSettings.shared.autoOfflineAfterSend }
        |> distinctUntilChanged
        |> deliverOn(self.queue)).start(next: { [weak self] enabled in
            if !enabled {
                self?.pendingOffline = false
                self?.sendCooldown?.invalidate()
                self?.sendCooldown = nil
            }
        })
        let suppressOnline = FermionSettings.shared.changes
        |> map { FermionSettings.shared.suppressOnline }
        |> distinctUntilChanged
        self.shouldKeepOnlinePresenceDisposable = (combineLatest(shouldKeepOnlinePresence, suppressOnline)
        |> map { online, suppressed in online && !suppressed }
        |> distinctUntilChanged
        |> deliverOn(self.queue)).start(next: { [weak self] value in
            guard let `self` = self else {
                return
            }
            if self.wasOnline != value {
                self.wasOnline = value
                self.updatePresence(value)
            }
        })
    }
    
    deinit {
        assert(self.queue.isCurrent())
        self.shouldKeepOnlinePresenceDisposable?.dispose()
        self.autoOfflineDisposable?.dispose()
        self.sendCooldown?.invalidate()
        self.currentRequestDisposable.dispose()
        self.onlineTimer?.invalidate()
    }
    
    // Send immediately, then coalesce any burst into one trailing update.
    func didSendMessage() {
        guard FermionSettings.shared.autoOfflineAfterSend else { return }
        guard self.sendCooldown == nil else {
            self.pendingOffline = true
            return
        }
        self.updatePresence(false)
        let timer = SignalKitTimer(timeout: 1.0, repeat: false, completion: { [weak self] in
            guard let self else { return }
            self.sendCooldown = nil
            if self.pendingOffline {
                self.pendingOffline = false
                self.didSendMessage()
            }
        }, queue: self.queue)
        self.sendCooldown = timer
        timer.start()
    }

    private func updatePresence(_ isOnline: Bool) {
        let request: Signal<Api.Bool, MTRpcError>
        if isOnline {
            guard !FermionSettings.shared.suppressOnline else {
                return
            }
            let timer = SignalKitTimer(timeout: 30.0, repeat: false, completion: { [weak self] in
                guard let strongSelf = self else {
                    return
                }
                strongSelf.updatePresence(true)
            }, queue: self.queue)
            self.onlineTimer = timer
            timer.start()
            request = self.network.request(Api.functions.account.updateStatus(offline: .boolFalse))
        } else {
            self.onlineTimer?.invalidate()
            self.onlineTimer = nil
            request = self.network.request(Api.functions.account.updateStatus(offline: .boolTrue))
        }
        self.isPerformingUpdate.set(true)
        self.currentRequestDisposable.set((request
        |> `catch` { _ -> Signal<Api.Bool, NoError> in
            return .single(.boolFalse)
        }
        |> deliverOn(self.queue)).start(completed: { [weak self] in
            guard let strongSelf = self else {
                return
            }
            strongSelf.isPerformingUpdate.set(false)
        }))
    }
}

final class AccountPresenceManager {
    private let queue = Queue()
    private let impl: QueueLocalObject<AccountPresenceManagerImpl>
    
    init(shouldKeepOnlinePresence: Signal<Bool, NoError>, network: Network) {
        let queue = self.queue
        self.impl = QueueLocalObject(queue: self.queue, generate: {
            return AccountPresenceManagerImpl(queue: queue, shouldKeepOnlinePresence: shouldKeepOnlinePresence, network: network)
        })
    }
    
    func didSendMessage() {
        self.impl.with { $0.didSendMessage() }
    }

    func isPerformingUpdate() -> Signal<Bool, NoError> {
        return Signal { subscriber in
            let disposable = MetaDisposable()
            self.impl.with { impl in
                disposable.set(impl.isPerformingUpdate.get().start(next: { value in
                    subscriber.putNext(value)
                }))
            }
            return disposable
        }
    }
}
