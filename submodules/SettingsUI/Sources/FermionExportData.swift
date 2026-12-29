import Foundation
import Postbox
import SwiftSignalKit
import TelegramCore
import UniformTypeIdentifiers

enum FermionExportScope {
    case chat(EnginePeer)
    case account

    var limits: FermionExportLimits {
        switch self {
        case .chat: return FermionExportLimits(chats: 1, perChat: 5_000, examined: 5_000, textBytes: 8 * 1024 * 1024)
        case .account: return FermionExportLimits(chats: 100, perChat: 500, examined: 12_000, textBytes: 16 * 1024 * 1024)
        }
    }
}

struct FermionExportLimits {
    let chats: Int
    let perChat: Int
    let examined: Int
    let textBytes: Int
}

struct FermionExportAttachment {
    let resources: [MediaResourceId]
    let name: String
    let fileExtension: String
    let kind: String

    init(image: TelegramMediaImage) {
        self.resources = image.representations.sorted { lhs, rhs in
            Int64(lhs.dimensions.width) * Int64(lhs.dimensions.height) > Int64(rhs.dimensions.width) * Int64(rhs.dimensions.height)
        }.map { $0.resource.id }
        self.name = "Photo"
        self.fileExtension = "jpg"
        self.kind = "photo"
    }

    init(file: TelegramMediaFile) {
        self.resources = [file.resource.id]
        let suggestedExtension = file.fileName.map { ($0 as NSString).pathExtension }
        self.fileExtension = Self.safeExtension(suggestedExtension)
            ?? Self.safeExtension(UTType(mimeType: file.mimeType)?.preferredFilenameExtension) ?? "bin"
        self.name = file.fileName.map { String($0.prefix(255)) } ?? "File." + self.fileExtension
        self.kind = file.isVideo ? "video" : "file"
    }

    private static func safeExtension(_ value: String?) -> String? {
        guard let value, (1 ... 12).contains(value.utf8.count),
              value.utf8.allSatisfy({ (48 ... 57).contains($0) || (65 ... 90).contains($0) || (97 ... 122).contains($0) }) else {
            return nil
        }
        return value.lowercased()
    }
}

struct FermionExportMessage {
    let id: MessageId
    let peerId: PeerId?
    let revision: FermionHistoryStore.Revision
    let attachments: [FermionExportAttachment]

    var entities: [MessageTextEntity] { revision.text.isEmpty ? [] : revision.entities }

    var text: String {
        if !revision.text.isEmpty { return revision.text }
        return revision.attachments.map { $0.name ?? "[" + $0.kind + "]" }.joined(separator: "\n")
    }

    init(message: Message, revision: FermionHistoryStore.Revision, includeMedia: Bool) {
        self.id = message.id
        self.peerId = message.effectiveAuthor?.id
        self.revision = revision
        self.attachments = includeMedia ? message.media.compactMap { media in
            if let image = media as? TelegramMediaImage { return FermionExportAttachment(image: image) }
            if let file = media as? TelegramMediaFile { return FermionExportAttachment(file: file) }
            return nil
        } : []
    }
}

struct FermionExportChat {
    let peer: EnginePeer
    let messages: [FermionExportMessage]
}

struct FermionExportSnapshot {
    var chats: [FermionExportChat] = []
    var reachedLimit = false
    var timestamps: ClosedRange<Int32>?

    static func fetch(engine: TelegramEngine, peer: EnginePeer, account: Account, includeMedia: Bool,
                      timestamps: ClosedRange<Int32>?) -> Signal<Self?, NoError> {
        let limits = FermionExportScope.chat(peer).limits
        let job = FermionRemoteExportAccumulator()
        func finish(truncated: Bool) -> Signal<Self?, NoError> {
            let messages = job.messages.sorted { lhs, rhs in
                lhs.revision.messageDate == rhs.revision.messageDate ? lhs.id.id < rhs.id.id : lhs.revision.messageDate < rhs.revision.messageDate
            }
            let chats = messages.isEmpty ? [] : [FermionExportChat(peer: peer, messages: messages)]
            return .single(Self(chats: chats, reachedLimit: truncated, timestamps: timestamps))
        }
        func page(offset: Int32) -> Signal<Self?, NoError> {
            let remaining = limits.examined - job.examined
            return engine.messages.fermionRemoteHistoryPage(peerId: peer.id, offsetId: offset,
                through: timestamps?.upperBound, limit: Int32(min(100, remaining)))
            |> timeout(20.0, queue: .concurrentDefaultQueue(), alternate: .single(nil))
            |> mapToSignal { result -> Signal<Self?, NoError> in
                guard let result else { return .single(nil) }
                job.examined += result.examinedCount
                for message in result.messages.sorted(by: { $0.index > $1.index }) {
                    guard timestamps?.contains(message.timestamp) ?? true, job.seen.insert(message.id).inserted,
                          let revision = FermionHistoryStore.snapshot(message) else { continue }
                    let cost = revision.text.utf8.count + 1024
                    guard cost <= limits.textBytes - job.bytes else { return finish(truncated: true) }
                    job.bytes += cost
                    job.messages.append(FermionExportMessage(message: message, revision: revision, includeMedia: includeMedia))
                }
                if let timestamps, result.messages.contains(where: { $0.timestamp < timestamps.lowerBound }) {
                    return finish(truncated: false)
                }
                guard let next = result.nextOffset else { return finish(truncated: false) }
                guard job.examined < limits.examined else { return finish(truncated: true) }
                return page(offset: next)
            }
        }
        return account.postbox.transaction { transaction in
            transaction.getPeer(peer.id).map { Self.canExport(transaction: transaction, peer: $0, accountId: account.peerId) } ?? false
        }
        |> mapToSignal { $0 ? page(offset: 0) : .single(nil) }
    }

    static func read(transaction: Transaction, scope: FermionExportScope, accountId: PeerId, includeMedia: Bool,
                     timestamps: ClosedRange<Int32>? = nil) -> Self {
        var result = Self(timestamps: timestamps)
        let limits = scope.limits
        let peers: [Peer]
        switch scope {
        case let .chat(peer):
            peers = transaction.getPeer(peer.id).map { [$0] } ?? []
        case .account:
            let available = [PeerGroupId.root, Namespaces.PeerGroup.archive].flatMap { group in
                transaction.getChatListPeers(groupId: group, filterPredicate: nil, additionalFilter: { peer in
                    Self.canExport(transaction: transaction, peer: peer, accountId: accountId)
                })
            }
            var seen = Set<PeerId>()
            let candidates = available.compactMap { peer -> (Peer, MessageIndex)? in
                guard seen.insert(peer.id).inserted,
                      let top = transaction.getTopPeerMessageIndex(peerId: peer.id, namespace: Namespaces.Message.Cloud) else { return nil }
                return (peer, top)
            }.sorted { $0.1 > $1.1 }
            result.reachedLimit = candidates.count > limits.chats
            peers = candidates.prefix(limits.chats).map(\.0)
        }

        var bytes = 0
        var left = limits.examined
        for peer in peers {
            guard left > 0, bytes < limits.textBytes else {
                result.reachedLimit = true
                break
            }
            guard Self.canExport(transaction: transaction, peer: peer, accountId: accountId) else { continue }
            var messages: [FermionExportMessage] = []
            let window = min(limits.perChat, left)
            let leftBeforeChat = left
            Self.scan(transaction: transaction, peer: peer.id, timestamps: timestamps, limit: window + 1) { message in
                // The extra row distinguishes a complete cache from a truncated export.
                let scanned = leftBeforeChat - left
                guard scanned < window else {
                    result.reachedLimit = true
                    return false
                }
                left -= 1
                if let revision = FermionHistoryStore.snapshot(message) {
                    let cost = revision.text.utf8.count + 1024
                    guard cost <= limits.textBytes - bytes else {
                        bytes = limits.textBytes
                        result.reachedLimit = true
                        return false
                    }
                    bytes += cost
                    messages.append(FermionExportMessage(message: message, revision: revision, includeMedia: includeMedia))
                }
                return true
            }
            if !messages.isEmpty {
                result.chats.append(FermionExportChat(peer: EnginePeer(peer), messages: messages.reversed()))
            }
        }
        return result
    }

    private static func scan(transaction: Transaction, peer: PeerId, timestamps: ClosedRange<Int32>?, limit: Int,
                             visit: (Message) -> Bool) {
        let namespace = Namespaces.Message.Cloud
        guard let timestamps else {
            transaction.scanTopMessages(peerId: peer, namespace: namespace, limit: limit, visit)
            return
        }

        let lower = MessageIndex(id: MessageId(peerId: peer, namespace: namespace, id: 0), timestamp: timestamps.lowerBound)
        var upper = MessageIndex.upperBound(peerId: peer, timestamp: timestamps.upperBound, namespace: namespace)
        var includeUpper = true
        var remaining = limit
        while remaining > 0 {
            let count = min(remaining, 64)
            let page = transaction.getMessages(peerId: peer, namespace: namespace, from: upper, includeFrom: includeUpper, to: lower, limit: count)
            for message in page where timestamps.contains(message.timestamp) {
                guard visit(message) else { return }
            }
            guard page.count == count, let last = page.last, last.index < upper else { break }
            upper = last.index
            includeUpper = false
            remaining -= page.count
        }
    }

    static func canExport(transaction: Transaction, peer: Peer, accountId: PeerId) -> Bool {
        if let user = peer as? TelegramUser {
            if let data = transaction.getPeerCachedData(peerId: user.id) as? CachedUserData {
                return !data.flags.contains(.copyProtectionEnabled) && !data.flags.contains(.myCopyProtectionEnabled)
            }
            return user.id == accountId
        }
        if let group = peer as? TelegramGroup { return !group.flags.contains(.copyProtectionEnabled) }
        if let channel = peer as? TelegramChannel { return !channel.flags.contains(.copyProtectionEnabled) }
        return false
    }
}

private final class FermionRemoteExportAccumulator {
    var examined = 0
    var bytes = 0
    var seen = Set<MessageId>()
    var messages: [FermionExportMessage] = []
}
