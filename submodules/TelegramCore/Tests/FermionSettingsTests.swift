import Foundation
import SwiftSignalKit
import XCTest
@testable import TelegramCore

final class FermionSettingsTests: XCTestCase {
    private var suite: String!
    private var defaults: UserDefaults!
    private var settings: FermionSettings!

    override func setUp() {
        super.setUp()
        self.suite = "FermionSettingsTests." + UUID().uuidString
        self.defaults = UserDefaults(suiteName: self.suite)
        self.settings = FermionSettings(defaults: self.defaults)
    }

    override func tearDown() {
        self.defaults.removePersistentDomain(forName: self.suite)
        self.settings = nil
        self.defaults = nil
        super.tearDown()
    }

    func testMenuResetOnlyTouchesItsOwnPreferences() {
        settings.set(.favoriteSettings, ["fermion.menuSave"])
        settings.set(.menuSave, false)
        settings.set(.menuOrder, ["fermion.menuSave", "removed", "fermion.menuSave"])
        settings.set(.historyRetentionDays, 90)
        settings.set(.shotWallpaper, false)
        XCTAssertEqual(settings.messageActionOrder.first, "fermion.menuSave")
        XCTAssertEqual(Set(settings.messageActionOrder).count, 6)
        XCTAssertEqual(settings.messageActionOrder.count, 6)
        settings.reset(switches: [.menuSave], choices: [], menuOrder: true)
        XCTAssertTrue(settings.value(.menuSave))
        XCTAssertEqual(settings.value(.menuOrder), [])
        XCTAssertEqual(settings.value(.favoriteSettings), ["fermion.menuSave"])
        XCTAssertEqual(settings.value(.historyRetentionDays), 90)
        XCTAssertFalse(settings.value(.shotWallpaper))
        settings.reset(switches: [.shotWallpaper], choices: [], menuOrder: false)
        XCTAssertTrue(settings.value(.shotWallpaper))
    }

    func testConfirmationsAreIndependentAndOptIn() {
        let keys: [FermionKey<Bool>] = [.confirmStickers, .confirmGifs, .confirmCalls, .previewRecordings]
        XCTAssertTrue(keys.allSatisfy { !settings.value($0) })
        settings.set(.confirmCalls, true)
        let restored = FermionSettings(defaults: defaults)
        XCTAssertEqual(keys.map { restored.value($0) }, [false, false, true, false])
    }

    func testSavingTimedMediaIsOptInAndSeparateFromCopyAndSave() {
        XCTAssertFalse(settings.value(.saveTtlMedia))
        settings.set(.bypassNoForwards, true)
        XCTAssertFalse(settings.value(.saveTtlMedia))
        settings.set(.saveTtlMedia, true)
        XCTAssertTrue(FermionSettings(defaults: defaults).value(.saveTtlMedia))
    }

    func testSecretChatCapturePreferenceIsScopedToSecretChats() {
        let secret = PeerId(namespace: Namespaces.Peer.SecretChat, id: ._internalFromInt64Value(1))
        let user = PeerId(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(1))
        XCTAssertTrue(settings.blocksSecretChatCapture(peerId: secret))
        XCTAssertFalse(settings.blocksSecretChatCapture(peerId: user))
        XCTAssertFalse(settings.blocksSecretChatCapture(peerId: nil))
        settings.set(.allowSecretScreenshots, true)
        XCTAssertFalse(FermionSettings(defaults: defaults).blocksSecretChatCapture(peerId: secret))
    }

    func testNotificationExtensionReceivesTheCurrentPreference() {
        let extensionSuite = suite + ".notifications"
        defer { UserDefaults(suiteName: extensionSuite)?.removePersistentDomain(forName: extensionSuite) }
        settings.set(.disableNotificationDelay, true)
        XCTAssertFalse(FermionSettings.prefersFastMessageNotifications(appGroup: extensionSuite))
        settings.configureNotificationDefaults(appGroup: extensionSuite)
        XCTAssertTrue(FermionSettings.prefersFastMessageNotifications(appGroup: extensionSuite))
        settings.set(.disableNotificationDelay, false)
        XCTAssertFalse(FermionSettings.prefersFastMessageNotifications(appGroup: extensionSuite))
    }

    func testDefaultsAndMigration() {
        XCTAssertTrue(self.settings.disableAds)
        XCTAssertTrue(self.settings.showPeerId)
        XCTAssertFalse(self.settings.hidePhoneNumber)
        XCTAssertFalse(self.settings.hideAllChatsTab)
        XCTAssertFalse(self.settings.hideFolderCounters)
        XCTAssertFalse(self.settings.hideSimilarChannels)
        XCTAssertFalse(self.settings.suppressOnline)
        XCTAssertFalse(self.settings.suppressTyping)

        self.defaults.set(false, forKey: "fermion.disableAds")
        self.defaults.set(true, forKey: "fermion.hidePhoneNumber")
        let restored = FermionSettings(defaults: self.defaults)
        XCTAssertFalse(restored.disableAds)
        XCTAssertTrue(restored.hidePhoneNumber)
    }

    func testPreferenceTypesAndPersistence() {
        let days = FermionKey<Int>("days", 30)
        let title = FermionKey<String>("title", "")
        XCTAssertEqual(self.settings.value(days), 30)
        self.settings.set(days, 7)
        self.settings.set(title, "Тест")
        self.settings.set(.hideFolderCounters, true)
        let restored = FermionSettings(defaults: self.defaults)
        XCTAssertEqual(restored.value(days), 7)
        XCTAssertEqual(restored.value(title), "Тест")
        XCTAssertTrue(restored.hideFolderCounters)
    }

    func testSwitchPreservesChosenOptions() {
        self.settings.set(.ghostDontSendTyping, false)
        XCTAssertFalse(self.settings.suppressOnline)
        self.settings.set(.ghostMode, true)
        XCTAssertTrue(self.settings.suppressOnline)
        XCTAssertFalse(self.settings.suppressTyping)
        self.settings.set(.ghostMode, false)
        XCTAssertFalse(self.settings.suppressOnline)
        self.settings.set(.ghostMode, true)
        XCTAssertTrue(self.settings.suppressOnline)
        XCTAssertFalse(self.settings.suppressTyping)
        self.settings.set(.ghostDontSendTyping, true)
        self.settings.set(.ghostDontSendOnline, false)
        XCTAssertFalse(self.settings.suppressOnline)
        XCTAssertTrue(self.settings.suppressTyping)
    }

    func testDeselectingLastOptionStopsModeAndReenablingRestoresBoth() {
        var states: [Bool] = []
        let subscription = self.settings.signal(.ghostMode).start(next: { states.append($0) })
        defer { subscription.dispose() }
        self.settings.set(.ghostMode, true)
        self.settings.set(.ghostDontSendOnline, false)
        self.settings.set(.ghostDontSendTyping, false)
        XCTAssertFalse(self.settings.value(.ghostMode))
        self.settings.set(.ghostMode, true)
        XCTAssertTrue(self.settings.suppressOnline)
        XCTAssertTrue(self.settings.suppressTyping)
        XCTAssertFalse(self.settings.suppressMessageReads)
        XCTAssertFalse(self.settings.suppressStoryReads)
        XCTAssertEqual(states, [false, true, false, true])
    }

    func testUpdatingExistingInstallationKeepsReadBehaviour() {
        self.defaults.set(true, forKey: "fermion.ghostMode")
        let updated = FermionSettings(defaults: self.defaults)
        XCTAssertTrue(updated.suppressOnline)
        XCTAssertTrue(updated.suppressTyping)
        XCTAssertFalse(updated.suppressMessageReads)
        XCTAssertFalse(updated.suppressStoryReads)
    }

    func testReadOptionsWorkIndependentlyAndPersist() {
        self.settings.set(.ghostDontSendOnline, false)
        self.settings.set(.ghostDontSendTyping, false)
        self.settings.set(.ghostDontReadStories, true)
        XCTAssertFalse(self.settings.suppressStoryReads)
        self.settings.set(.ghostMode, true)
        XCTAssertTrue(self.settings.suppressStoryReads)
        XCTAssertFalse(self.settings.suppressMessageReads)
        XCTAssertFalse(self.settings.suppressOnline)
        XCTAssertFalse(self.settings.suppressTyping)
        self.settings.set(.ghostDontReadMessages, true)
        self.settings.set(.ghostDontReadStories, false)
        let restored = FermionSettings(defaults: self.defaults)
        XCTAssertTrue(restored.suppressMessageReads)
        XCTAssertFalse(restored.suppressStoryReads)
        restored.set(.ghostDontReadMessages, false)
        XCTAssertFalse(restored.value(.ghostMode))
    }

    func testAutomaticReadsRespectChatVisibilityAndLiveSwitches() {
        let visible = ValuePromise<Bool>(true)
        var permissions: [Bool] = []
        let disposable = self.settings.automaticReadPermission(visible.get()).start(next: { permissions.append($0) })
        defer { disposable.dispose() }
        self.settings.set(.ghostDontReadMessages, true)
        self.settings.set(.ghostMode, true)
        self.settings.set(.ghostDontReadStories, true)
        visible.set(false)
        self.settings.set(.ghostMode, false)
        XCTAssertEqual(permissions, [true, false])
        visible.set(true)
        self.settings.set(.ghostMode, true)
        self.settings.set(.ghostDontReadMessages, false)
        XCTAssertEqual(permissions, [true, false, true, false, true])
    }

    func testAutoOfflineRequiresHiddenPresence() {
        self.settings.set(.ghostMode, true)
        XCTAssertFalse(self.settings.autoOfflineAfterSend)
        self.settings.set(.ghostAutoOffline, true)
        XCTAssertTrue(self.settings.autoOfflineAfterSend)
        self.settings.set(.ghostDontSendOnline, false)
        XCTAssertFalse(self.settings.autoOfflineAfterSend)
        self.settings.set(.ghostDontSendOnline, true)
        self.settings.set(.ghostMode, false)
        XCTAssertFalse(self.settings.autoOfflineAfterSend)
        let restored = FermionSettings(defaults: self.defaults)
        restored.set(.ghostMode, true)
        XCTAssertTrue(restored.autoOfflineAfterSend)
    }

    func testAllGhostCombinations() {
        let options: [FermionKey<Bool>] = [.ghostDontSendOnline, .ghostDontSendTyping, .ghostDontReadMessages, .ghostDontReadStories]
        for mask in 1 ..< (1 << options.count) {
            self.settings.set(.ghostMode, false)
            for (index, key) in options.enumerated() {
                self.settings.set(key, mask & (1 << index) != 0)
            }
            XCTAssertFalse(self.settings.suppressMessageReads || self.settings.suppressStoryReads)
            self.settings.set(.ghostMode, true)
            XCTAssertEqual(self.settings.suppressOnline, mask & 1 != 0)
            XCTAssertEqual(self.settings.suppressTyping, mask & 2 != 0)
            XCTAssertEqual(self.settings.suppressMessageReads, mask & 4 != 0)
            XCTAssertEqual(self.settings.suppressStoryReads, mask & 8 != 0)
        }
    }

    func testAdSignalIgnoresUnrelatedChanges() {
        var values: [Bool] = []
        let subscription = self.settings.signal(.disableAds).start(next: { values.append($0) })
        defer { subscription.dispose() }
        self.settings.set(.hidePhoneNumber, true)
        self.settings.set(.disableAds, false)
        self.settings.set(.disableAds, false)
        self.settings.set(.ghostMode, true)
        self.settings.set(.disableAds, true)
        XCTAssertEqual(values, [true, false, true])
    }
}
