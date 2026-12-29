import Foundation
import Postbox
import SwiftSignalKit


enum RecentlyUsedMediaCategory {
    case stickers
}

func addSynchronizeRecentlyUsedMediaOperation(transaction: Transaction, category: RecentlyUsedMediaCategory, operation: SynchronizeRecentlyUsedMediaOperationContent) {
    let tag: PeerOperationLogTag
    switch category {
        case .stickers:
            tag = OperationLogTags.SynchronizeRecentlyUsedStickers
    }
    let peerId = PeerId(0)
    
    var removeOperations: [(SynchronizeRecentlyUsedMediaOperation, Int32)] = []
    transaction.operationLogEnumerateEntries(peerId: peerId, tag: tag, { entry in
        if let operation = entry.contents as? SynchronizeRecentlyUsedMediaOperation {
            if case .sync = operation.content {
                removeOperations.append((operation, entry.tagLocalIndex))
                return true
            } else {
                return false
            }
        } else {
            return false
        }
    })
    
    for (_, topLocalIndex) in removeOperations {
        let _ = transaction.operationLogRemoveEntry(peerId: peerId, tag: tag, tagLocalIndex: topLocalIndex)
    }
    
    transaction.operationLogAddEntry(peerId: peerId, tag: tag, tagLocalIndex: .automatic, tagMergedIndex: .automatic, contents: SynchronizeRecentlyUsedMediaOperation(content: operation))
    transaction.operationLogAddEntry(peerId: peerId, tag: tag, tagLocalIndex: .automatic, tagMergedIndex: .automatic, contents: SynchronizeRecentlyUsedMediaOperation(content: .sync))
}

func updateRecentStickerLists(transaction: Transaction, file: TelegramMediaFile) {
    guard let contents = CodableEntry(RecentMediaItem(file)) else { return }
    let item = OrderedItemListEntry(id: RecentMediaItemId(file.fileId).rawValue, contents: contents)
    transaction.addOrMoveToFirstPositionOrderedItemListItem(collectionId: Namespaces.OrderedItemList.CloudRecentStickers,
                                                           item: item, removeTailIfCountExceeds: 20)
    if FermionSettings.shared.value(.extendedRecentStickers) {
        transaction.addOrMoveToFirstPositionOrderedItemListItem(collectionId: Namespaces.OrderedItemList.FermionRecentStickers,
                                                               item: item, removeTailIfCountExceeds: 60)
    }
}

func addRecentlyUsedSticker(transaction: Transaction, fileReference: FileMediaReference) {
    if let resource = fileReference.media.resource as? CloudDocumentMediaResource {
        updateRecentStickerLists(transaction: transaction, file: fileReference.media)
        addSynchronizeRecentlyUsedMediaOperation(transaction: transaction, category: .stickers, operation: .add(id: resource.fileId, accessHash: resource.accessHash, fileReference: fileReference))
    }
}

func _internal_removeRecentlyUsedSticker(transaction: Transaction, fileReference: FileMediaReference) {
    if let resource = fileReference.media.resource as? CloudDocumentMediaResource {
        let id = RecentMediaItemId(fileReference.media.fileId).rawValue
        transaction.removeOrderedItemListItem(collectionId: Namespaces.OrderedItemList.CloudRecentStickers, itemId: id)
        transaction.removeOrderedItemListItem(collectionId: Namespaces.OrderedItemList.FermionRecentStickers, itemId: id)
        addSynchronizeRecentlyUsedMediaOperation(transaction: transaction, category: .stickers, operation: .remove(id: resource.fileId, accessHash: resource.accessHash))
    }
}

func _internal_clearRecentlyUsedStickers(transaction: Transaction) {
    transaction.replaceOrderedItemListItems(collectionId: Namespaces.OrderedItemList.CloudRecentStickers, items: [])
    transaction.replaceOrderedItemListItems(collectionId: Namespaces.OrderedItemList.FermionRecentStickers, items: [])
    addSynchronizeRecentlyUsedMediaOperation(transaction: transaction, category: .stickers, operation: .clear)
}

func _internal_clearRecentlyUsedEmoji(transaction: Transaction) {
    transaction.replaceOrderedItemListItems(collectionId: Namespaces.OrderedItemList.LocalRecentEmoji, items: [])
}
