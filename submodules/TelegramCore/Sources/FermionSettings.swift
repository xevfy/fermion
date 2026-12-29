import Foundation
import SwiftSignalKit

/// Keys are declared here so the UI and engine always agree on type, name and default.
public struct FermionKey<Value: Equatable & Sendable>: Sendable {
    public let name: String
    let initial: Value

    public init(_ name: String, _ initial: Value) {
        self.name = "fermion." + name
        self.initial = initial
    }
}

public extension FermionKey where Value == Bool {
    static let disableAds = FermionKey("disableAds", true)
    static let hidePhoneNumber = FermionKey("hidePhoneNumber", false)
    static let hideSimilarChannels = FermionKey("hideSimilarChannels", false)
    static let hideAllChatsTab = FermionKey("hideAllChatsTab", false)
    static let hideFolderCounters = FermionKey("hideFolderCounters", false)
    static let showPeerId = FermionKey("showPeerId", true)

    static let ghostMode = FermionKey("ghostMode", false)
    static let saveDeletedHistory = FermionKey("saveDeletedHistory", false)
    static let saveEditHistory = FermionKey("saveEditHistory", false)
    static let retainClosedChats = FermionKey("retainClosedChats", false)
    static let allowSecretScreenshots = FermionKey("allowSecretScreenshots", false)
    static let disableNotificationDelay = FermionKey("disableNotificationDelay", false)
    static let wideMessages = FermionKey("wideMessages", false)
    static let confirmStickers = FermionKey("confirmStickers", false)
    static let confirmGifs = FermionKey("confirmGifs", false)
    static let previewRecordings = FermionKey("previewRecordings", false)
    static let confirmCalls = FermionKey("confirmCalls", false)
    static let simpleQuotes = FermionKey("simpleQuotes", false)
    static let ghostStealthSend = FermionKey("ghostStealthSend", false)
    static let hideArchive = FermionKey("hideArchive", false)
    static let hideGreetingStickers = FermionKey("hideGreetingStickers", false)
    static let disableChatThemes = FermionKey("disableChatThemes", false)
    static let shotNames = FermionKey("shotNames", true)
    static let shotAvatars = FermionKey("shotAvatars", true)
    static let shotStatus = FermionKey("shotStatus", true)
    static let shotWallpaper = FermionKey("shotWallpaper", true)
    static let menuCopy = FermionKey("menuCopy", true)
    static let menuSave = FermionKey("menuSave", true)
    static let menuEditHistory = FermionKey("menuEditHistory", true)
    static let menuScreenshot = FermionKey("menuScreenshot", true)
    static let menuAddFilter = FermionKey("menuAddFilter", false)
    static let textAssistant = FermionKey("textAssistant", false)
    static let menuDeleteForMe = FermionKey("menuDeleteForMe", true)
    static let extendedPlaybackControls = FermionKey("extendedPlaybackControls", false)
    static let showCameraZoomSlider = FermionKey("showCameraZoomSlider", false)
    static let preferUltraWideCamera = FermionKey("preferUltraWideCamera", false)
    static let prefer60FpsRoundVideo = FermionKey("prefer60FpsRoundVideo", false)
    static let networkSpeedBoost = FermionKey("networkSpeedBoost", false)
    static let extendedRecentStickers = FermionKey("extendedRecentStickers", false)
    static let hideBlockedMessages = FermionKey("hideBlockedMessages", false)
    static let bypassNoForwards = FermionKey("bypassNoForwards", false)
    static let saveTtlMedia = FermionKey("saveTtlMedia", false)
    static let ghostAutoOffline = FermionKey("ghostAutoOffline", false)
    static let ghostDontSendOnline = FermionKey("ghostDontSendOnline", true)
    static let ghostDontSendTyping = FermionKey("ghostDontSendTyping", true)
    static let ghostDontReadMessages = FermionKey("ghostDontReadMessages", false)
    static let ghostDontReadStories = FermionKey("ghostDontReadStories", false)

    static let ghostOptions: [FermionKey<Bool>] = [.ghostDontSendOnline, .ghostDontSendTyping, .ghostDontReadMessages, .ghostDontReadStories]
}

public extension FermionKey where Value == Int {
    static let wifiProxyRule = FermionKey("wifiProxyRule", 0)
    static let cellularProxyRule = FermionKey("cellularProxyRule", 0)
    static let vpnProxyRule = FermionKey("vpnProxyRule", 0)
    static let customMonoFont = FermionKey("customMonoFont", 0)
    static let deletedMarkerStyle = FermionKey("deletedMarkerStyle", 1)
    static let historyRetentionDays = FermionKey("historyRetentionDays", 30)
}

public extension FermionKey where Value == [Data] {
    static let textPlugins = FermionKey("textPlugins", [])
}

public extension FermionKey where Value == [String] {
    static let menuOrder = FermionKey("menuOrder", [])
    static let favoriteSettings = FermionKey("favoriteSettings", [])
}

public enum FermionProxyRuleNetwork: CaseIterable {
    case wifi
    case cellular
    case vpn

    public var preference: FermionKey<Int> {
        switch self {
        case .wifi: return .wifiProxyRule
        case .cellular: return .cellularProxyRule
        case .vpn: return .vpnProxyRule
        }
    }

    public func title(russian: Bool) -> String {
        switch self {
        case .wifi: return "Wi-Fi"
        case .cellular: return russian ? "Сотовая сеть" : "Cellular"
        case .vpn: return "VPN"
        }
    }
}

public enum FermionProxyRule: Int, CaseIterable {
    case keep = 0
    case selected = 1
    case direct = 2

    public func title(russian: Bool) -> String {
        switch self {
        case .keep: return russian ? "Оставить как есть" : "Leave as is"
        case .selected: return russian ? "Включить выбранный прокси" : "Enable selected proxy"
        case .direct: return russian ? "Прямое подключение" : "Connect directly"
        }
    }
}

/// Device-wide preferences, shared by all accounts in this installation.
public final class FermionSettings: @unchecked Sendable {
    public static let shared = FermionSettings(defaults: .standard)

    private let defaults: UserDefaults
    private let lock = NSLock()
    private let updates = ValuePromise<Bool>(false, ignoreRepeated: false)
    private var notificationDefaults: UserDefaults?

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    public func configureNotificationDefaults(appGroup: String) {
        self.lock.lock()
        defer { self.lock.unlock() }
        self.notificationDefaults = UserDefaults(suiteName: appGroup)
        self.notificationDefaults?.set(self.read(.disableNotificationDelay), forKey: FermionKey<Bool>.disableNotificationDelay.name)
    }

    public static func prefersFastMessageNotifications(appGroup: String) -> Bool {
        return UserDefaults(suiteName: appGroup)?.bool(forKey: FermionKey<Bool>.disableNotificationDelay.name) ?? false
    }

    public var changes: Signal<Void, NoError> {
        return self.updates.get() |> map { _ in () }
    }

    private func read<T>(_ key: FermionKey<T>) -> T {
        return self.defaults.object(forKey: key.name) as? T ?? key.initial
    }

    public func value<T>(_ key: FermionKey<T>) -> T {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.read(key)
    }

    public func signal<T>(_ key: FermionKey<T>) -> Signal<T, NoError> {
        return self.changes |> map { self.value(key) } |> distinctUntilChanged
    }

    public func set<T>(_ key: FermionKey<T>, _ value: T) {
        self.lock.lock()
        guard self.read(key) != value else {
            self.lock.unlock()
            return
        }
        self.defaults.set(value, forKey: key.name)
        if key.name == FermionKey<Bool>.disableNotificationDelay.name {
            self.notificationDefaults?.set(value, forKey: key.name)
        }

        // Never show an active master switch with no protections selected.
        if self.read(.ghostMode) && !FermionKey<Bool>.ghostOptions.contains(where: { self.read($0) }) {
            if key.name == FermionKey<Bool>.ghostMode.name {
                for option in FermionKey<Bool>.ghostOptions where option.initial {
                    self.defaults.set(true, forKey: option.name)
                }
            } else {
                self.defaults.set(false, forKey: FermionKey<Bool>.ghostMode.name)
            }
        }
        self.lock.unlock()
        self.updates.set(true)
    }

    /// A page reset is one update. Never reset account data or credentials.
    public func reset(switches: [FermionKey<Bool>], choices: [FermionKey<Int>], menuOrder: Bool) {
        self.lock.lock()
        for key in switches {
            self.defaults.removeObject(forKey: key.name)
            if key.name == FermionKey<Bool>.disableNotificationDelay.name {
                self.notificationDefaults?.set(key.initial, forKey: key.name)
            }
        }
        for key in choices { self.defaults.removeObject(forKey: key.name) }
        if menuOrder { self.defaults.removeObject(forKey: FermionKey<[String]>.menuOrder.name) }
        self.lock.unlock()
        self.updates.set(true)
    }

    /// Keep newly introduced actions, ignore unknown or duplicated stored identifiers.
    public var messageActionOrder: [String] {
        let keys: [FermionKey<Bool>] = [.menuEditHistory, .menuAddFilter, .menuScreenshot, .menuCopy, .menuSave, .menuDeleteForMe]
        let defaults = keys.map { $0.name }
        var remaining = Set(defaults)
        return (self.value(.menuOrder) + defaults).filter { remaining.remove($0) != nil }
    }

    public var disableAds: Bool { self.value(.disableAds) }
    public var hidePhoneNumber: Bool { self.value(.hidePhoneNumber) }
    public var hideSimilarChannels: Bool { self.value(.hideSimilarChannels) }
    public var hideAllChatsTab: Bool { self.value(.hideAllChatsTab) }
    public var hideFolderCounters: Bool { self.value(.hideFolderCounters) }
    public var showPeerId: Bool { self.value(.showPeerId) }

    private func enabledInGhostMode(_ key: FermionKey<Bool>) -> Bool {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.read(.ghostMode) && self.read(key)
    }

    public var delayOutgoingText: Bool {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.read(.ghostMode) && self.read(.ghostDontSendOnline) && self.read(.ghostStealthSend)
    }

    var autoOfflineAfterSend: Bool {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.read(.ghostMode) && self.read(.ghostDontSendOnline) && self.read(.ghostAutoOffline)
    }

    var suppressOnline: Bool { self.enabledInGhostMode(.ghostDontSendOnline) }
    var suppressTyping: Bool { self.enabledInGhostMode(.ghostDontSendTyping) }
    public var suppressMessageReads: Bool { self.enabledInGhostMode(.ghostDontReadMessages) }
    var suppressStoryReads: Bool { self.enabledInGhostMode(.ghostDontReadStories) }

    /// Only automatic reads are gated. Explicit "Mark as Read" actions use the engine directly.
    public func automaticReadPermission(_ canRead: Signal<Bool, NoError>) -> Signal<Bool, NoError> {
        return combineLatest(canRead, self.changes)
        |> map { allowed, _ in allowed && !self.suppressMessageReads }
        |> distinctUntilChanged
    }
}
