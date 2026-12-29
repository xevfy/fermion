import Postbox
import SwiftSignalKit
import TelegramApi

public struct FermionRemoteChatHistoryPage {
    public let messages: [Message]
    public let examinedCount: Int
    public let nextOffset: Int32?
}

public extension TelegramEngine.Messages {
    /// Fetches one page without storing the messages or changing read state.
    func fermionRemoteHistoryPage(peerId: PeerId, offsetId: Int32, through: Int32?, limit: Int32)
        -> Signal<FermionRemoteChatHistoryPage?, NoError> {
        return account.postbox.transaction { transaction -> Api.InputPeer? in
            guard peerId.namespace != Namespaces.Peer.SecretChat, let peer = transaction.getPeer(peerId) else { return nil }
            return apiInputPeer(peer)
        }
        |> mapToSignal { input -> Signal<FermionRemoteChatHistoryPage?, NoError> in
            guard let input else { return .single(nil) }
            let count = max(1, min(limit, 100))
            let startDate = offsetId == 0 ? (through.map { Int32(clamping: Int64($0) + 1) } ?? 0) : 0
            let history = self.account.network.request(Api.functions.messages.getHistory(peer: input, offsetId: offsetId,
                offsetDate: startDate, addOffset: 0, limit: count, maxId: 0, minId: 0, hash: 0), automaticFloodWait: false)
            |> map(Optional.init)
            |> `catch` { _ -> Signal<Api.messages.Messages?, NoError> in .single(nil) }
            return history
            |> mapToSignal { raw -> Signal<FermionRemoteChatHistoryPage?, NoError> in
                let messages: [Api.Message]
                let chats: [Api.Chat]
                let users: [Api.User]
                switch raw {
                case let .messages(data): (messages, chats, users) = (data.messages, data.chats, data.users)
                case let .messagesSlice(data): (messages, chats, users) = (data.messages, data.chats, data.users)
                case let .channelMessages(data): (messages, chats, users) = (data.messages, data.chats, data.users)
                case .messagesNotModified, nil: return .single(nil)
                }
                let nextOffset = messages.map(\.rawId).filter { $0 > 0 }.min()
                if offsetId != 0, let nextOffset, nextOffset >= offsetId {
                    return .single(nil)
                }
                return self.account.postbox.transaction { transaction in
                    var peers = AccumulatedPeers(transaction: transaction, chats: chats, users: users)
                    if peers.peers[peerId] == nil, let peer = transaction.getPeer(peerId) { peers.peers[peerId] = peer }
                    let isForum = peers.get(peerId)?.isForumOrMonoForum ?? false
                    let accountPeerId = self.account.peerId
                    let rendered = messages.compactMap { message -> Message? in
                        guard message.peerId == peerId,
                              offsetId == 0 || message.rawId < offsetId,
                              let stored = StoreMessage(apiMessage: message, accountPeerId: accountPeerId, peerIsForum: isForum) else { return nil }
                        return locallyRenderedMessage(message: stored, peers: peers)
                    }
                    return FermionRemoteChatHistoryPage(messages: rendered, examinedCount: messages.count,
                        nextOffset: nextOffset)
                }
            }
        }
    }
}
