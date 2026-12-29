import Foundation
import Postbox
import SwiftSignalKit
import XCTest
@testable import TelegramCore

final class FermionHistoryTests: XCTestCase {
    private let account = PeerId(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(10))
    private let other = PeerId(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(20))
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let suite = "FermionHistoryTests." + UUID().uuidString
    private lazy var defaults = UserDefaults(suiteName: suite)!
    private lazy var settings = FermionSettings(defaults: defaults)
    private var date = Date()
    private lazy var store = FermionHistoryStore(directory: directory, settings: settings, now: { [unowned self] in self.date })

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    private func result<T>(_ signal: Signal<T, NoError>) throws -> T {
        let done = expectation(description: "History operation")
        var output: T?
        let disposable = signal.start(next: { value in
            output = value
            done.fulfill()
        })
        defer { disposable.dispose() }
        wait(for: [done], timeout: 10)
        return try XCTUnwrap(output)
    }

    private func incoming(_ text: String, peer: PeerId = SparseFixtures.channelId, id: Int32 = 1) -> Message {
        SparseFixtures.message(peer, id, timestamp: 100).withUpdatedText(text).withUpdatedFlags([.Incoming])
    }

    private func replacement(_ id: MessageId, _ text: String) -> StoreMessage {
        StoreMessage(id: .Id(id), customStableId: nil, globallyUniqueId: nil, groupingKey: nil, threadId: nil, timestamp: 100,
            flags: [.Incoming], tags: [], globalTags: [], localTags: [], forwardInfo: nil, authorId: nil,
            text: text, attributes: [], media: [])
    }

    func testOffByDefaultAndIndependentSwitches() throws {
        let m = incoming("до")
        let updated = replacement(m.id, "после")
        store.captureEdit(account: account, old: m, new: updated)
        store.captureDeletions(account: account, ids: [m.id]) { _ in XCTFail("disabled"); return m }
        XCTAssertFalse(try result(store.hasRevisions(account: account, message: m.id)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        settings.set(.saveDeletedHistory, true)
        store.captureEdit(account: account, old: m, new: updated)
        store.captureDeletions(account: account, ids: [m.id]) { _ in m }
        XCTAssertTrue(try result(store.hasDeletedMessages(account: account, peer: m.id.peerId)))
        XCTAssertFalse(try result(store.hasRevisions(account: account, message: m.id)))
        settings.set(.saveDeletedHistory, false)
        XCTAssertEqual(try result(store.deletedMessages(account: account, peer: m.id.peerId)).count, 1)
    }

    func testSnapshotGuardsAndReplayDeduplication() throws {
        settings.set(.saveDeletedHistory, true)
        settings.set(.saveEditHistory, true)
        let m = incoming("обычное")
        let secret = PeerId(namespace: Namespaces.Peer.SecretChat, id: ._internalFromInt64Value(22))
        let ignored = [
            incoming("секрет", peer: secret),
            incoming("таймер", id: 2).withUpdatedAttributes([AutoremoveTimeoutMessageAttribute(timeout: 60, countdownBeginTime: nil)]),
            incoming("очистка", id: 3).withUpdatedAttributes([AutoclearTimeoutMessageAttribute(timeout: 600, countdownBeginTime: nil)]),
            incoming("защищено", id: 4).withUpdatedFlags([.Incoming, .CopyProtected])
        ]
        for message in ignored {
            XCTAssertNil(FermionHistoryStore.snapshot(message))
            store.captureEdit(account: account, old: message, new: replacement(message.id, "x"))
            XCTAssertFalse(try result(store.hasRevisions(account: account, message: message.id)))
        }
        let rows = ignored + [incoming("исходящее", id: 5).withUpdatedFlags([]), m]
        let ids = rows.map(\.id) + [m.id, incoming("нет в базе", id: 6).id]
        store.captureDeletions(account: account, ids: ids) { id in rows.first { $0.id == id } }
        let deleted = try result(store.deletedMessages(account: account, peer: m.id.peerId))
        XCTAssertEqual(deleted.map { $0.revision.text }, [m.text])
        XCTAssertFalse(try result(store.hasDeletedMessages(account: account, peer: secret)))
    }

    func testPreviousVersionsAndDeletionSurviveReopen() throws {
        settings.set(.saveEditHistory, true)
        settings.set(.saveDeletedHistory, true)
        let original = incoming("one")
        let id = original.id
        store.captureEdit(account: account, old: original, new: replacement(id, "one"))
        XCTAssertFalse(try result(store.hasRevisions(account: account, message: id)))
        let entity = MessageTextEntity(range: 0 ..< 3, type: .Bold)
        let bold = [TextEntitiesMessageAttribute(entities: [entity])]
        let formatted = replacement(id, "one").withUpdatedAttributes(bold)
        store.captureEdit(account: account, old: original, new: formatted)
        store.captureEdit(account: account, old: original, new: formatted)
        store.captureEdit(account: account, old: original.withUpdatedAttributes(bold), new: replacement(id, "two"))
        store.captureDeletions(account: account, ids: [id]) { _ in original.withUpdatedText("two") }
        XCTAssertTrue(try result(store.hasRevisions(account: account, message: id)))
        let reopened = FermionHistoryStore(directory: directory, settings: settings)
        let revisions = try result(reopened.revisions(account: account, message: id))
        XCTAssertEqual(revisions.map(\.entities), [[entity], []])
        let deleted = try result(reopened.deletedMessages(account: account, peer: id.peerId))
        XCTAssertEqual(deleted.map { $0.revision.text }, ["two"])
        XCTAssertEqual(deleted.map(\.hasEdits), [true])
    }

    func testIsolationRetentionAndAccountClear() throws {
        settings.set(.saveDeletedHistory, true)
        let first = incoming("first")
        let second = incoming("second", peer: SparseFixtures.groupId)
        for message in [first, second] {
            store.captureDeletions(account: account, ids: [message.id]) { _ in message }
        }
        XCTAssertEqual(try result(store.deletedMessages(account: account, peer: first.id.peerId)).map { $0.revision.text }, ["first"])
        XCTAssertFalse(try result(store.hasDeletedMessages(account: other, peer: first.id.peerId)))
        date.addTimeInterval(8 * 86400)
        store.captureDeletions(account: other, ids: [first.id]) { _ in first }
        XCTAssertTrue(try result(store.hasDeletedMessages(account: account, peer: second.id.peerId)))
        settings.set(.historyRetentionDays, 7)
        XCTAssertFalse(try result(store.hasDeletedMessages(account: account, peer: second.id.peerId)))
        settings.set(.historyRetentionDays, 90)
        XCTAssertFalse(try result(store.hasDeletedMessages(account: account, peer: first.id.peerId)))
        store.captureDeletions(account: account, ids: [first.id]) { _ in first }
        XCTAssertTrue(try result(store.clear(account: account)))
        XCTAssertFalse(try result(store.hasDeletedMessages(account: account, peer: first.id.peerId)))
        XCTAssertTrue(try result(store.hasDeletedMessages(account: other, peer: first.id.peerId)))
    }

    func testRecordAndPayloadBudgets() throws {
        settings.set(.saveDeletedHistory, true)
        let peer = SparseFixtures.groupId
        let ids = (1 ... 4002).map { SparseFixtures.messageId(peer, Int32($0)) }
        store.captureDeletions(account: account, ids: ids) { id in incoming("x", peer: peer, id: id.id) }
        let counts = try result(store.counts(account: account) |> take(1))
        XCTAssertEqual(counts?.deleted, 4000)
        XCTAssertEqual(counts?.edits, 0)
        XCTAssertTrue(try result(store.clear(account: account)))
        let long = String(repeating: "a", count: 60_000)
        let batch = Array(ids.prefix(290))
        store.captureDeletions(account: account, ids: batch) { id in incoming(long, peer: peer, id: id.id) }
        let saved = try result(store.deletedMessages(account: account, peer: peer))
        XCTAssertEqual(saved.first?.id, batch.last?.id)
        XCTAssertLessThan(saved.count, batch.count)
        XCTAssertGreaterThan(saved.count, 250)
        XCTAssertLessThanOrEqual(saved.count * long.utf8.count, 16 * 1024 * 1024)
    }

    func testMarkersAndArchiveRoundTrip() throws {
        settings.set(.saveDeletedHistory, true)
        settings.set(.saveEditHistory, true)
        let first = incoming("one")
        let archived = incoming("two", id: 2)
        store.captureEdit(account: account, old: first, new: replacement(first.id, "edit"))
        let appeared = expectation(description: "Deleted message became visible in the open chat")
        let watch = (store.deletedMessageUpdates(account: account, peer: archived.id.peerId)
        |> filter { !$0.isEmpty }
        |> take(1)).start(next: { displayed in
            XCTAssertEqual(displayed.map(\.id), [archived.id.id])
            XCTAssertEqual(displayed.map(\.revision.text), [archived.text])
            XCTAssertEqual(displayed.map(\.revision.messageDate), [archived.timestamp])
            appeared.fulfill()
        })
        defer { watch.dispose() }
        store.captureDeletions(account: account, ids: [archived.id]) { _ in archived }
        store.captureDeletions(account: other, ids: [first.id]) { _ in first }
        wait(for: [appeared], timeout: 10)
        let url = directory.appendingPathComponent("Fermion-History.sqlite")
        XCTAssertTrue(try result(store.exportHistory(account: account, destination: url)))
        XCTAssertFalse(try result(store.importHistory(account: other, archive: url)))
        XCTAssertTrue(try result(store.clear(account: account)))
        XCTAssertTrue(try result(store.importHistory(account: account, archive: url)))
        XCTAssertTrue(try result(store.importHistory(account: account, archive: url)))
        XCTAssertEqual(try result(store.revisions(account: account, message: first.id)).map(\.text), ["one"])
        XCTAssertEqual(try result(store.deletedMessages(account: account, peer: first.id.peerId)).map(\.id), [archived.id.id])
        XCTAssertEqual(try result(store.deletedMessages(account: other, peer: first.id.peerId)).map(\.id), [first.id.id])
    }

    func testMultiBatchDeletionKeepsNewestFirst() throws {
        settings.set(.saveDeletedHistory, true)
        let peer = SparseFixtures.groupId
        let ids = (1 ... 251).map { SparseFixtures.messageId(peer, Int32($0)) }
        store.captureDeletions(account: account, ids: ids) { id in incoming("batch", peer: peer, id: id.id) }
        XCTAssertEqual(try result(store.deletedMessages(account: account, peer: peer)).map(\.id), ids.reversed().map(\.id))
    }

    func testClosedChatSnapshotsRespectOptInAndRoundTrip() throws {
        let peer = SparseFixtures.channelId
        let newest = incoming("new", peer: peer, id: 2)
        let oldest = incoming("old", peer: peer, id: 1)
        let protected = incoming("protected", peer: peer, id: 3).withUpdatedFlags([.Incoming, .CopyProtected])
        let messages = [protected, newest, oldest, incoming("other chat", peer: SparseFixtures.groupId)]
        store.captureClosedChat(account: account, peerId: peer, title: "Test channel", messages: messages)
        XCTAssertTrue(try result(store.closedChats(account: account)).isEmpty)

        settings.set(.retainClosedChats, true)
        for _ in 0 ..< 2 {
            store.captureClosedChat(account: account, peerId: peer, title: "Test channel", messages: messages)
        }
        XCTAssertEqual(try result(store.closedChats(account: account)).map(\.title), ["Test channel"])
        XCTAssertEqual(try result(store.closedChats(account: account)).map(\.count), [2])
        XCTAssertEqual(try result(store.closedChatMessages(account: account, peer: peer)).map(\.revision.text), ["old", "new"])
        XCTAssertTrue(try result(store.deletedMessages(account: account, peer: peer)).isEmpty)
        XCTAssertTrue(try result(store.closedChats(account: other)).isEmpty)
        XCTAssertEqual(try result(store.counts(account: account))?.edits, 0)
        XCTAssertEqual(try result(store.counts(account: account))?.deleted, 0)

        let archive = directory.appendingPathComponent("closed-history.sqlite")
        XCTAssertTrue(try result(store.exportHistory(account: account, destination: archive)))
        XCTAssertTrue(try result(store.clear(account: account)))
        XCTAssertTrue(try result(store.closedChats(account: account)).isEmpty)
        XCTAssertTrue(try result(store.importHistory(account: account, archive: archive)))
        XCTAssertEqual(try result(store.closedChatMessages(account: account, peer: peer)).map(\.id), [1, 2])
    }

    func testAccountRemovalDropsQueuedHistoryForThatAccount() throws {
        settings.set(.saveDeletedHistory, true)
        settings.set(.retainClosedChats, true)
        let message = incoming("archived")
        for id in [account, other] {
            store.captureClosedChat(account: id, peerId: message.id.peerId, title: "Channel", messages: [message])
        }
        XCTAssertEqual(try result(store.closedChats(account: account)).count, 1)
        store.remove(account: account)
        store.captureDeletions(account: account, ids: [message.id]) { _ in message }
        store.captureClosedChat(account: account, peerId: message.id.peerId, title: "Channel", messages: [message])
        XCTAssertTrue(try result(store.closedChats(account: account)).isEmpty)
        XCTAssertTrue(try result(store.deletedMessages(account: account, peer: message.id.peerId)).isEmpty)
        XCTAssertEqual(try result(store.closedChats(account: other)).count, 1)
        store.activate(account: account)
        store.captureClosedChat(account: account, peerId: message.id.peerId, title: "Channel", messages: [message])
        XCTAssertEqual(try result(store.closedChats(account: account)).count, 1)
    }

    func testOpenDeletedHistoryUpdatesAfterCaptureAndClear() throws {
        settings.set(.saveDeletedHistory, true)
        let message = incoming("archived")
        let loaded = expectation(description: "Initial archive")
        let captured = expectation(description: "Deletion appeared")
        let cleared = expectation(description: "Archive cleared")
        var updates: [[Int32]] = []
        let disposable = (store.deletedMessageUpdates(account: account, peer: message.id.peerId)
        |> deliverOnMainQueue).start(next: { messages in
            updates.append(messages.map(\.id))
            switch updates.count {
            case 1: loaded.fulfill()
            case 2: captured.fulfill()
            case 3: cleared.fulfill()
            default: XCTFail("Unexpected update")
            }
        })
        defer { disposable.dispose() }

        wait(for: [loaded], timeout: 10)
        store.captureDeletions(account: account, ids: [message.id]) { _ in message }
        wait(for: [captured], timeout: 10)
        XCTAssertTrue(try result(store.clear(account: account)))
        wait(for: [cleared], timeout: 10)
        XCTAssertEqual(updates, [[], [message.id.id], []])
    }
}
