import Foundation
import Postbox
import SwiftSignalKit
import sqlcipher

public final class FermionHistoryStore {
    public struct Revision: Codable, Equatable {
        public struct Attachment: Codable, Equatable {
            public let kind: String
            public let name: String?
            public let identifier: MediaId?
        }

        public let text: String
        public let entities: [MessageTextEntity]
        public let attachments: [Attachment]
        public let messageDate: Int32
        public let savedAt: Int64
        public let author: String?
        public let editedAt: Int32?
        var closedChatTitle: String?
    }

    public struct DeletedMessage: Equatable {
        public let id: Int32
        public let revision: Revision
        public let hasEdits: Bool
    }

    public struct ClosedChat: Equatable {
        public let peerId: PeerId
        public let title: String?
        public let count: Int
    }

    public struct ClosedChatMessage: Equatable {
        public let id: Int32
        public let revision: Revision
    }

    private enum EntryKind: Int64 {
        case edit = 0
        case deleted = 1
        case closedChat = 2

        var preference: FermionKey<Bool> {
            switch self {
            case .edit: return .saveEditHistory
            case .deleted: return .saveDeletedHistory
            case .closedChat: return .retainClosedChats
            }
        }
    }

    public static let shared = FermionHistoryStore()

    private let queue = Queue(name: "FermionHistoryStore")
    private let maxRevisions = 4000
    private let updates = ValuePromise<Bool>(false, ignoreRepeated: false)
    private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    private var db: OpaquePointer?
    private var removedAccounts = Set<PeerId>()

    private let databaseURL: URL
    private let settings: FermionSettings
    private let now: () -> Date
    private var retentionDisposable: Disposable?

    init(directory: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0],
         settings: FermionSettings = .shared, now: @escaping () -> Date = Date.init) {
        self.now = now
        self.databaseURL = directory.appendingPathComponent("FermionHistory", isDirectory: true)
            .appendingPathComponent("history.sqlite")
        self.settings = settings
        self.retentionDisposable = settings.signal(.historyRetentionDays).start(next: { [weak self] days in
            guard let self else { return }
            let cutoff = self.expirationDate(days: days)
            self.queue.async { [weak self] in
                guard let self, self.hasDatabase else { return }
                self.execute("DELETE FROM revisions WHERE captured < ?", values: [cutoff])
                self.updates.set(true)
            }
        })
    }

    private var hasDatabase: Bool {
        db != nil || FileManager.default.fileExists(atPath: databaseURL.path)
    }

    deinit {
        retentionDisposable?.dispose()
        if let db { sqlite3_close(db) }
    }

    private func query<T>(_ read: @escaping () -> T) -> Signal<T, NoError> {
        Signal { subscriber in
            // A write can notify subscribers on this queue. Always put reads behind
            // pending batches, including a refresh triggered by an earlier batch.
            self.queue.justDispatch {
                subscriber.putNext(read())
                subscriber.putCompletion()
            }
            return EmptyDisposable
        }
    }

    public func revisions(account: PeerId, message: MessageId) -> Signal<[Revision], NoError> {
        query {
            guard self.hasDatabase else { return [] }
            return self.readRevisions(account: account, message: message, limit: 100)
        }
    }

    public func hasRevisions(account: PeerId, message: MessageId) -> Signal<Bool, NoError> {
        exists("SELECT 1 FROM revisions WHERE account=? AND peer=? AND namespace=? AND message=? AND deleted=0 AND captured>=? LIMIT 1",
               values: key(account: account, message: message))
    }

    public func hasDeletedMessages(account: PeerId, peer: PeerId) -> Signal<Bool, NoError> {
        exists("SELECT 1 FROM revisions WHERE account=? AND peer=? AND deleted=1 AND captured>=? LIMIT 1",
               values: [account.toInt64(), peer.toInt64()])
    }

    private func exists(_ sql: String, values: [Int64]) -> Signal<Bool, NoError> {
        query {
            guard self.hasDatabase, let statement = self.prepare(sql, values: values + [self.cutoff]) else { return false }
            defer { sqlite3_finalize(statement) }
            return sqlite3_step(statement) == SQLITE_ROW
        }
    }

    public func deletedMessages(account: PeerId, peer: PeerId) -> Signal<[DeletedMessage], NoError> {
        query { self.readDeleted(account: account, peer: peer) }
    }

    public func deletedMessageUpdates(account: PeerId, peer: PeerId) -> Signal<[DeletedMessage], NoError> {
        updates.get()
        |> mapToSignal { _ in self.deletedMessages(account: account, peer: peer) }
        |> distinctUntilChanged
    }

    public func closedChats(account: PeerId) -> Signal<[ClosedChat], NoError> {
        updates.get() |> mapToSignal { _ in
            self.query {
                let sql = """
                SELECT r.peer, r.content, c.messages FROM (
                    SELECT max(sequence) AS latest, count(*) AS messages FROM revisions
                    WHERE account=? AND deleted=2 AND captured>=? GROUP BY peer
                ) c JOIN revisions r ON r.sequence=c.latest ORDER BY r.captured DESC, r.sequence DESC
                """
                guard self.hasDatabase, let statement = self.prepare(sql, values: [account.toInt64(), self.cutoff]) else { return [] }
                defer { sqlite3_finalize(statement) }
                let decoder = JSONDecoder()
                var result: [ClosedChat] = []
                while sqlite3_step(statement) == SQLITE_ROW {
                    let peerId = PeerId(sqlite3_column_int64(statement, 0))
                    let title = self.decodeRevision(statement, column: 1, decoder: decoder)?.closedChatTitle
                    result.append(ClosedChat(peerId: peerId, title: title, count: Int(sqlite3_column_int(statement, 2))))
                }
                return result
            }
        }
        |> distinctUntilChanged
    }

    public func closedChatMessages(account: PeerId, peer: PeerId) -> Signal<[ClosedChatMessage], NoError> {
        updates.get() |> mapToSignal { _ in
            self.query {
                let sql = "SELECT message, content FROM revisions WHERE account=? AND peer=? AND deleted=2 AND captured>=?"
                guard self.hasDatabase, let statement = self.prepare(sql, values: [account.toInt64(), peer.toInt64(), self.cutoff]) else { return [] }
                defer { sqlite3_finalize(statement) }
                let decoder = JSONDecoder()
                var result: [ClosedChatMessage] = []
                while sqlite3_step(statement) == SQLITE_ROW {
                    if let revision = self.decodeRevision(statement, column: 1, decoder: decoder) {
                        result.append(ClosedChatMessage(id: sqlite3_column_int(statement, 0), revision: revision))
                    }
                }
                return result.sorted {
                    $0.revision.messageDate == $1.revision.messageDate ? $0.id < $1.id : $0.revision.messageDate < $1.revision.messageDate
                }
            }
        }
        |> distinctUntilChanged
    }

    private func decodeRevision(_ statement: OpaquePointer, column: Int32, decoder: JSONDecoder) -> Revision? {
        guard let bytes = sqlite3_column_blob(statement, column) else { return nil }
        return try? decoder.decode(Revision.self, from: Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, column))))
    }

    public struct Counts {
        public let edits: Int
        public let deleted: Int
        public let contentBytes: Int64
    }

    public func counts(account: PeerId) -> Signal<Counts?, NoError> {
        updates.get() |> mapToSignal { _ -> Signal<Counts?, NoError> in
            self.query {
                guard self.hasDatabase else { return Counts(edits: 0, deleted: 0, contentBytes: 0) }
                let sql = "SELECT coalesce(sum(deleted=0), 0), coalesce(sum(deleted=1), 0), coalesce(sum(length(content)), 0) FROM revisions WHERE account=? AND captured>=?"
                guard let statement = self.prepare(sql, values: [account.toInt64(), self.cutoff]) else { return nil }
                defer { sqlite3_finalize(statement) }
                guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
                let deleted = Int(sqlite3_column_int(statement, 1))
                return Counts(edits: Int(sqlite3_column_int(statement, 0)), deleted: deleted, contentBytes: sqlite3_column_int64(statement, 2))
            }
        }
    }

    public func clear(account: PeerId) -> Signal<Bool, NoError> {
        query { self.clearAccountHistory(account) }
    }

    public func activate(account: PeerId) {
        queue.justDispatch {
            self.removedAccounts.remove(account)
        }
    }

    public func remove(account: PeerId) {
        queue.justDispatch {
            self.removedAccounts.insert(account)
            _ = self.clearAccountHistory(account)
        }
    }

    private func clearAccountHistory(_ account: PeerId) -> Bool {
        guard self.hasDatabase else { return true }
        let cleared = self.execute("DELETE FROM revisions WHERE account = ?", values: [account.toInt64()])
        if cleared { self.updates.set(true) }
        return cleared
    }

    // Only copy value snapshots out of the replay transaction. SQLite work stays on our queue.
    func captureDeletions(account: PeerId, ids: [MessageId], lookup: (MessageId) -> Message?) {
        guard settings.value(.saveDeletedHistory) else { return }
        var batch: [(MessageId, Revision)] = []
        for id in ids {
            guard id.namespace == Namespaces.Message.Cloud, let message = lookup(id), message.id == id,
                  message.flags.contains(.Incoming), let revision = Self.snapshot(message, at: now()) else { continue }
            batch.append((id, revision))
            if batch.count == 100 {
                enqueue(batch, account: account, kind: .deleted)
                batch.removeAll(keepingCapacity: true)
            }
        }
        if !batch.isEmpty { enqueue(batch, account: account, kind: .deleted) }
    }

    func captureClosedChat(account: PeerId, peerId: PeerId, title: String, messages: [Message]) {
        guard settings.value(.retainClosedChats),
              peerId.namespace == Namespaces.Peer.CloudGroup || peerId.namespace == Namespaces.Peer.CloudChannel else { return }
        let captured = now()
        let title = String(title.prefix(255))
        let batch = messages.prefix(1000).compactMap { message -> (MessageId, Revision)? in
            guard message.id.peerId == peerId, var revision = Self.snapshot(message, at: captured) else { return nil }
            revision.closedChatTitle = title
            return (message.id, revision)
        }
        if !batch.isEmpty {
            enqueue(Array(batch.reversed()), account: account, kind: .closedChat)
        }
    }

    func captureEdit(account: PeerId, old: Message, new: StoreMessage) {
        guard settings.value(.saveEditHistory), Self.allowedMedia(new.media),
              !new.attributes.contains(where: { $0 is AutoremoveTimeoutMessageAttribute || $0 is AutoclearTimeoutMessageAttribute }),
              !new.flags.contains(.CopyProtected) else { return }
        let entities = old.textEntitiesAttribute?.entities ?? []
        let updatedEntities = (new.attributes.first(where: { $0 is TextEntitiesMessageAttribute }) as? TextEntitiesMessageAttribute)?.entities ?? []
        let mediaChanged = old.media.count != new.media.count || zip(old.media, new.media).contains { previous, updated in
            !previous.isSemanticallyEqual(to: updated)
        }
        guard old.text != new.text || entities != updatedEntities || mediaChanged else { return }
        guard let revision = Self.snapshot(old, at: now()) else { return }
        enqueue([(old.id, revision)], account: account, kind: .edit)
    }

    private static func allowedMedia(_ media: [Media]) -> Bool {
        !media.contains { $0 is TelegramMediaAction || $0 is TelegramMediaPaidContent || $0 is TelegramMediaInvoice
            || $0 is TelegramMediaExpiredContent || $0 is TelegramMediaStory }
    }

    public static func snapshot(_ message: Message, at date: Date = Date()) -> Revision? {
        guard message.id.namespace == Namespaces.Message.Cloud, message.id.peerId.namespace != Namespaces.Peer.SecretChat,
              !message.isSelfExpiring, !message.containsSecretMedia, !message.isCopyProtected(), allowedMedia(message.media) else { return nil }
        let attachments: [Revision.Attachment] = message.media.compactMap { media in
            if media is TelegramMediaImage { return .init(kind: "photo", name: nil, identifier: media.id) }
            if let file = media as? TelegramMediaFile {
                return .init(kind: file.isVideo ? "video" : "file", name: file.fileName.map { String($0.prefix(255)) }, identifier: media.id)
            }
            if media is TelegramMediaWebpage { return .init(kind: "link", name: nil, identifier: media.id) }
            return nil
        }
        guard !message.text.isEmpty || !attachments.isEmpty else { return nil }
        let author: String?
        switch message.effectiveAuthor {
        case let user as TelegramUser:
            let name = [user.firstName, user.lastName].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
            author = name.isEmpty ? nil : name
        case let channel as TelegramChannel:
            author = channel.title
        case let group as TelegramGroup:
            author = group.title
        default:
            author = nil
        }
        let edit = message.attributes.first { $0 is EditedMessageAttribute } as? EditedMessageAttribute
        return Revision(text: message.text, entities: message.textEntitiesAttribute?.entities ?? [],
                        attachments: attachments, messageDate: message.timestamp, savedAt: Int64(date.timeIntervalSince1970),
                        author: author.map { String($0.prefix(255)) }, editedAt: edit?.date)
    }

    private func open() -> OpaquePointer? {
        if let db { return db }
        do {
            let databaseURL = self.databaseURL
            var directory = databaseURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            #if os(iOS)
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: directory.path)
            #endif
            var attributes = URLResourceValues()
            attributes.isExcludedFromBackup = true
            try directory.setResourceValues(attributes)
            var handle: OpaquePointer?
            let status = sqlite3_open_v2(databaseURL.path, &handle,
                                         SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
            guard status == SQLITE_OK, let handle else {
                if let handle { sqlite3_close(handle) }
                return nil
            }
            sqlite3_busy_timeout(handle, 1000)
            let schema = """
            PRAGMA secure_delete = ON;
            CREATE TABLE IF NOT EXISTS revisions (
              sequence INTEGER PRIMARY KEY,
              account INTEGER NOT NULL,
              peer INTEGER NOT NULL,
              namespace INTEGER NOT NULL,
              message INTEGER NOT NULL,
              captured INTEGER NOT NULL,
              deleted INTEGER NOT NULL DEFAULT 0,
              content BLOB NOT NULL
            );
            CREATE INDEX IF NOT EXISTS revisions_message ON revisions (account, peer, namespace, message, sequence);
            CREATE UNIQUE INDEX IF NOT EXISTS deleted_once ON revisions (account, peer, namespace, message) WHERE deleted=1;
            CREATE UNIQUE INDEX IF NOT EXISTS closed_chat_once ON revisions (account, peer, namespace, message) WHERE deleted=2;
            CREATE INDEX IF NOT EXISTS revisions_captured ON revisions (captured);
            CREATE INDEX IF NOT EXISTS revisions_deleted ON revisions (account, peer, deleted, sequence);
            """
            guard sqlite3_exec(handle, schema, nil, nil, nil) == SQLITE_OK else {
                sqlite3_close(handle)
                return nil
            }
            db = handle
            return handle
        } catch { return nil }
    }

    private func prepare(_ sql: String, values: [Int64]) -> OpaquePointer? {
        guard let db = open() else { return nil }
        return prepare(sql, in: db, values: values)
    }

    private func prepare(_ sql: String, in db: OpaquePointer, values: [Int64]) -> OpaquePointer? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v3(db, sql, -1, UInt32(SQLITE_PREPARE_NO_VTAB), &statement, nil) == SQLITE_OK, let statement else {
            if let statement { sqlite3_finalize(statement) }
            return nil
        }
        for (index, value) in values.enumerated() {
            if sqlite3_bind_int64(statement, Int32(index + 1), value) != SQLITE_OK {
                sqlite3_finalize(statement)
                return nil
            }
        }
        return statement
    }

    @discardableResult
    private func execute(_ sql: String, values: [Int64]) -> Bool {
        guard let statement = prepare(sql, values: values) else { return false }
        defer { sqlite3_finalize(statement) }
        return sqlite3_step(statement) == SQLITE_DONE
    }

    private func key(account: PeerId, message: MessageId) -> [Int64] {
        [account.toInt64(), message.peerId.toInt64(), Int64(message.namespace), Int64(message.id)]
    }

    private func enqueue(_ batch: [(MessageId, Revision)], account: PeerId, kind: EntryKind) {
        queue.async {
            guard !self.removedAccounts.contains(account), self.settings.value(kind.preference),
                  self.execute("BEGIN IMMEDIATE", values: []) else { return }
            self.execute("DELETE FROM revisions WHERE captured < ?", values: [self.cutoff])
            for (id, revision) in batch {
                self.insert(revision, account: account, message: id, kind: kind)
            }
            self.trimToBudget()
            if !self.execute("COMMIT", values: []) {
                self.execute("ROLLBACK", values: [])
            }
            self.updates.set(true)
        }
    }

    private func insert(_ revision: Revision, account: PeerId, message: MessageId, kind: EntryKind) {
        if kind == .edit, let latest = readRevisions(account: account, message: message, limit: 1).first,
           latest.text == revision.text, latest.entities == revision.entities, latest.attachments == revision.attachments {
            return
        }
        guard let data = try? JSONEncoder().encode(revision), data.count <= 64 * 1024,
              let statement = prepare("INSERT OR IGNORE INTO revisions (account, peer, namespace, message, captured, deleted, content) VALUES (?, ?, ?, ?, ?, ?, ?)",
                                      values: key(account: account, message: message) + [revision.savedAt, kind.rawValue]) else { return }
        let bound = data.withUnsafeBytes { bytes in
            sqlite3_bind_blob(statement, 7, bytes.baseAddress, Int32(bytes.count), sqliteTransient)
        }
        if bound == SQLITE_OK { _ = sqlite3_step(statement) }
        sqlite3_finalize(statement)
    }

    private func trimToBudget() {
        let bytes: Int64 = 16 * 1024 * 1024
        guard let check = prepare("SELECT count(*), coalesce(sum(length(content)), 0) FROM revisions", values: []) else { return }
        let overBudget = sqlite3_step(check) == SQLITE_ROW
            && (sqlite3_column_int64(check, 0) > Int64(maxRevisions) || sqlite3_column_int64(check, 1) > bytes)
        sqlite3_finalize(check)
        guard overBudget else { return }
        execute("""
            DELETE FROM revisions WHERE sequence IN (
                SELECT sequence FROM (
                    SELECT sequence, row_number() OVER (ORDER BY captured DESC, sequence DESC) AS position,
                           sum(length(content)) OVER (ORDER BY captured DESC, sequence DESC) AS bytes
                    FROM revisions
                ) WHERE position > ? OR bytes > ?
            )
            """, values: [Int64(maxRevisions), bytes])
    }

    private var cutoff: Int64 {
        expirationDate(days: settings.value(.historyRetentionDays))
    }

    private func expirationDate(days: Int) -> Int64 {
        Int64(now().timeIntervalSince1970) - Int64(max(1, min(90, days))) * 86_400
    }

    private func readDeleted(account: PeerId, peer: PeerId) -> [DeletedMessage] {
        let sql = """
        SELECT d.message, d.content, EXISTS(
            SELECT 1 FROM revisions r WHERE r.account=d.account AND r.peer=d.peer AND r.namespace=d.namespace
                AND r.message=d.message AND r.deleted=0 AND r.captured>=?3
        ) FROM revisions d
        WHERE d.account=?1 AND d.peer=?2 AND d.deleted=1 AND d.captured>=?3
        ORDER BY d.captured DESC, d.sequence DESC LIMIT 1000
        """
        guard hasDatabase, let statement = prepare(sql, values: [account.toInt64(), peer.toInt64(), cutoff]) else { return [] }
        defer { sqlite3_finalize(statement) }
        let decoder = JSONDecoder()
        var result: [DeletedMessage] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let bytes = sqlite3_column_blob(statement, 1) else { continue }
            let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 1)))
            if let revision = try? decoder.decode(Revision.self, from: data) {
                result.append(DeletedMessage(id: sqlite3_column_int(statement, 0), revision: revision, hasEdits: sqlite3_column_int(statement, 2) != 0))
            }
        }
        return result
    }

    private func readRevisions(account: PeerId, message: MessageId, limit: Int64) -> [Revision] {
        let sql = "SELECT content FROM revisions WHERE account=? AND peer=? AND namespace=? AND message=? AND deleted=0 AND captured>=? ORDER BY captured DESC, sequence DESC LIMIT ?"
        guard let statement = prepare(sql, values: key(account: account, message: message) + [cutoff, limit]) else { return [] }
        defer { sqlite3_finalize(statement) }
        let decoder = JSONDecoder()
        var result: [Revision] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let bytes = sqlite3_column_blob(statement, 0) else { continue }
            let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0)))
            if let revision = try? decoder.decode(Revision.self, from: data) { result.append(revision) }
        }
        return result
    }
}


extension FermionHistoryStore {
    private static let archiveApplicationId: Int64 = 0x4645524D
    private static let archiveMaximumBytes = 24 * 1024 * 1024

    public func exportHistory(account: PeerId, destination: URL) -> Signal<Bool, NoError> {
        query {
            guard !FileManager.default.fileExists(atPath: destination.path) else { return false }
            var output: OpaquePointer?
            let status = sqlite3_open_v2(destination.path, &output, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
            guard status == SQLITE_OK, let output else {
                if let output { sqlite3_close(output) }
                return false
            }
            defer { sqlite3_close(output) }
            let schema = """
            PRAGMA application_id = \(Self.archiveApplicationId);
            PRAGMA user_version = 2;
            CREATE TABLE history (account INTEGER, peer INTEGER, message INTEGER, captured INTEGER, deleted INTEGER, content BLOB);
            """
            guard sqlite3_exec(output, schema, nil, nil, nil) == SQLITE_OK else { return false }
            guard self.hasDatabase else { return true }
            guard let source = self.prepare("""
                SELECT peer, message, captured, deleted, content FROM revisions
                WHERE account=? AND namespace=? AND captured>=? ORDER BY captured, sequence
                """, values: [account.toInt64(), Int64(Namespaces.Message.Cloud), self.cutoff]) else { return false }
            defer { sqlite3_finalize(source) }
            guard let insert = self.prepare("INSERT INTO history VALUES (?, ?, ?, ?, ?, ?)", in: output, values: []) else { return false }
            defer { sqlite3_finalize(insert) }
            guard sqlite3_exec(output, "BEGIN", nil, nil, nil) == SQLITE_OK else { return false }
            var rowStatus = sqlite3_step(source)
            while rowStatus == SQLITE_ROW {
                let key = [account.toInt64()] + (0 ..< 4).map { sqlite3_column_int64(source, Int32($0)) }
                sqlite3_reset(insert)
                for (offset, value) in key.enumerated() {
                    guard sqlite3_bind_int64(insert, Int32(offset + 1), value) == SQLITE_OK else { return false }
                }
                guard sqlite3_bind_blob(insert, 6, sqlite3_column_blob(source, 4), sqlite3_column_bytes(source, 4), self.sqliteTransient) == SQLITE_OK,
                      sqlite3_step(insert) == SQLITE_DONE else { return false }
                rowStatus = sqlite3_step(source)
            }
            return rowStatus == SQLITE_DONE && sqlite3_exec(output, "COMMIT", nil, nil, nil) == SQLITE_OK
        }
    }

    public func importHistory(account: PeerId, archive: URL) -> Signal<Bool, NoError> {
        query {
            guard !self.removedAccounts.contains(account), let input = self.readArchive(archive, account: account) else { return false }
            guard !input.isEmpty else { return true }
            guard self.execute("BEGIN IMMEDIATE", values: []) else { return false }
            var committed = false
            defer { if !committed { self.execute("ROLLBACK", values: []) } }
            for (peer, id, revision, deleted) in input {
                let key = [account.toInt64(), peer, Int64(Namespaces.Message.Cloud), Int64(id)]
                guard let existing = self.prepare("""
                    SELECT content FROM revisions WHERE account=? AND peer=? AND namespace=? AND message=? AND captured=? AND deleted=?
                    """, values: key + [revision.savedAt, deleted]) else { return false }
                let alreadyImported = self.containsRevision(revision, in: existing)
                sqlite3_finalize(existing)
                if alreadyImported { continue }
                guard let data = try? JSONEncoder().encode(revision),
                      let insert = self.prepare("INSERT OR IGNORE INTO revisions (account, peer, namespace, message, captured, deleted, content) VALUES (?, ?, ?, ?, ?, ?, ?)",
                        values: key + [revision.savedAt, deleted]) else { return false }
                let inserted = data.withUnsafeBytes { bytes in
                    sqlite3_bind_blob(insert, 7, bytes.baseAddress, Int32(bytes.count), self.sqliteTransient) == SQLITE_OK
                        && sqlite3_step(insert) == SQLITE_DONE
                }
                sqlite3_finalize(insert)
                if !inserted { return false }
            }
            self.trimToBudget()
            committed = self.execute("COMMIT", values: [])
            if committed { self.updates.set(true) }
            return committed
        }
    }

    private func containsRevision(_ revision: Revision, in statement: OpaquePointer) -> Bool {
        let decoder = JSONDecoder()
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let blob = sqlite3_column_blob(statement, 0) else { continue }
            let data = Data(bytes: blob, count: Int(sqlite3_column_bytes(statement, 0)))
            if (try? decoder.decode(Revision.self, from: data)) == revision { return true }
        }
        return false
    }

    private func archivePragma(_ sql: String, in database: OpaquePointer) -> Int64? {
        guard let statement = self.prepare(sql, in: database, values: []) else { return nil }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        return sqlite3_column_int64(statement, 0)
    }

    private func readArchive(_ url: URL, account: PeerId) -> [(Int64, Int32, Revision, Int64)]? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        guard let size = try? file.seekToEnd(), size > 0, size <= UInt64(Self.archiveMaximumBytes),
              (try? file.seek(toOffset: 0)) != nil,
              let data = try? file.read(upToCount: Self.archiveMaximumBytes + 1), data.count == Int(size) else { return nil }
        var database: OpaquePointer?
        guard sqlite3_open(":memory:", &database) == SQLITE_OK, let database else {
            if let database { sqlite3_close(database) }
            return nil
        }
        defer { sqlite3_close(database) }
        guard let memory = sqlite3_malloc64(size) else { return nil }
        data.copyBytes(to: memory.assumingMemoryBound(to: UInt8.self), count: data.count)
        // SQLite owns this buffer after deserialize, including on failure.
        let flags = UInt32(SQLITE_DESERIALIZE_FREEONCLOSE | SQLITE_DESERIALIZE_READONLY)
        guard sqlite3_deserialize(database, "main", memory.assumingMemoryBound(to: UInt8.self), Int64(size), Int64(size), flags) == SQLITE_OK,
              sqlite3_exec(database, "PRAGMA trusted_schema=OFF; PRAGMA query_only=ON", nil, nil, nil) == SQLITE_OK,
              self.archivePragma("PRAGMA application_id", in: database) == Self.archiveApplicationId,
              let version = self.archivePragma("PRAGMA user_version", in: database),
              version == 1 || version == 2 else { return nil }
        guard let read = self.prepare("SELECT account, peer, message, captured, deleted, content FROM history ORDER BY rowid LIMIT ?",
                                             in: database, values: [Int64(self.maxRevisions + 1)]) else { return nil }
        defer { sqlite3_finalize(read) }
        let cutoff = self.cutoff
        let now = Int64(self.now().timeIntervalSince1970)
        let decoder = JSONDecoder()
        var result: [(Int64, Int32, Revision, Int64)] = []
        var rows = 0
        var totalBytes = 0
        var status = sqlite3_step(read)
        while status == SQLITE_ROW {
            rows += 1
            let peer = sqlite3_column_int64(read, 1)
            let namespace = (UInt64(bitPattern: peer) >> 32) & 7
            let deleted = sqlite3_column_int64(read, 4)
            let count = Int(sqlite3_column_bytes(read, 5))
            totalBytes += count
            guard rows <= self.maxRevisions, totalBytes <= 16 * 1024 * 1024,
                  sqlite3_column_int64(read, 0) == account.toInt64(), peer > 0, namespace <= 2,
                  let id = Int32(exactly: sqlite3_column_int64(read, 2)), id > 0,
                  deleted == 0 || deleted == 1 || (version == 2 && deleted == 2 && (namespace == 1 || namespace == 2)),
                  count > 0, count <= 64 * 1024, let blob = sqlite3_column_blob(read, 5),
                  let revision = try? decoder.decode(Revision.self, from: Data(bytes: blob, count: count)),
                  revision.savedAt == sqlite3_column_int64(read, 3), revision.savedAt <= now + 86_400 else { return nil }
            if revision.savedAt >= cutoff { result.append((peer, id, revision, deleted)) }
            status = sqlite3_step(read)
        }
        return status == SQLITE_DONE ? result : nil
    }
}
