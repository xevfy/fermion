import AccountContext
import Display
import ItemListUI
import SettingsUI
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import UIKit

private struct HistoryEntry: ItemListNodeEntry {
    enum Id: Hashable {
        case revision(Int)
        case deletedMessage(Int32)
        case search
        case placeholder
    }

    enum Content: Equatable {
        case message(String, String, Bool)
        case note(String)
        case search(String, String)
    }

    let stableId: Id
    let index: Int
    let section: ItemListSectionId
    let content: Content
    let action: ((String) -> Void)?

    init(_ id: Id, index: Int, section: ItemListSectionId, _ content: Content, action: ((String) -> Void)? = nil) {
        self.stableId = id
        self.index = index
        self.section = section
        self.content = content
        self.action = action
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.stableId == rhs.stableId && lhs.index == rhs.index && lhs.section == rhs.section && lhs.content == rhs.content
    }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.index < rhs.index }

    func item(presentationData data: ItemListPresentationData, arguments: Any) -> ListViewItem {
        switch content {
        case let .message(label, text, canOpen):
            return ItemListTextWithLabelItem(presentationData: data, label: label, text: text, style: .blocks,
                labelColor: .accent, enabledEntityTypes: [], multiline: true, sectionId: section,
                action: canOpen ? { action?("") } : nil)
        case let .note(text):
            return ItemListTextItem(presentationData: data, text: .plain(text), sectionId: section)
        case let .search(query, placeholder):
            return ItemListSingleLineInputItem(presentationData: data, systemStyle: .glass, title: NSAttributedString(string: ""),
                text: query, placeholder: placeholder, type: .regular(capitalization: false, autocorrection: false),
                spacing: 0, sectionId: section, textUpdated: { action?($0) }, action: {})
        }
    }
}

private func historyDateFormatter() -> DateFormatter {
    let formatter = DateFormatter()
    formatter.dateStyle = .medium
    formatter.timeStyle = .medium
    return formatter
}

func fermionEditHistoryController(context: AccountContext, id: EngineMessage.Id, current: FermionHistoryStore.Revision, deleted: Bool) -> ViewController {
    let signal = combineLatest(queue: .mainQueue(), context.sharedContext.presentationData,
                               FermionHistoryStore.shared.revisions(account: context.account.peerId, message: id))
    |> map { presentation, revisions -> (ItemListControllerState, (ItemListNodeState, Any)) in
        let data = ItemListPresentationData(presentation)
        let russian = presentation.strings.baseLanguageCode == "ru"
        func tr(_ ru: String, _ en: String) -> String { russian ? ru : en }
        let formatter = historyDateFormatter()
        var entries: [HistoryEntry] = []
        for (index, revision) in ([current] + revisions).enumerated() {
            let timestamp = revision.editedAt ?? revision.messageDate
            let date = formatter.string(from: Date(timeIntervalSince1970: Double(timestamp)))
            let title: String
            if index == 0 {
                title = deleted ? tr("До удаления", "Before deletion") : tr("Текущая версия", "Current version")
            } else {
                title = revision.editedAt == nil ? tr("Исходное сообщение", "Original message") : tr("Изменено", "Edited")
            }
            entries.append(HistoryEntry(.revision(index), index: index, section: index == 0 ? 0 : 1,
                .message(title + " · " + date, fermionHistoryText(revision, russian: russian), false)))
        }
        let state = ItemListControllerState(presentationData: data, title: .text(tr("История правок", "Edit history")),
            leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: presentation.strings.Common_Back))
        return (state, (ItemListNodeState(presentationData: data, entries: entries, style: .blocks, animateChanges: false), ()))
    }
    return ItemListController(context: context, state: signal)
}

func fermionDeletedMessagesController(context: AccountContext, peer: EnginePeer.Id) -> ViewController {
    let query = ValuePromise<String>("", ignoreRepeated: true)
    let formattingQueue = Queue()
    var open: ((FermionHistoryStore.DeletedMessage) -> Void)?
    let messages = combineLatest(context.sharedContext.presentationData,
                                 FermionHistoryStore.shared.deletedMessageUpdates(account: context.account.peerId, peer: peer))
    |> deliverOn(formattingQueue)
    |> map { presentation, deleted -> (PresentationData, [HistoryEntry]) in
        let russian = presentation.strings.baseLanguageCode == "ru"
        let formatter = historyDateFormatter()
        let entries = deleted.enumerated().map { index, item -> HistoryEntry in
            let revision = item.revision
            let date = formatter.string(from: Date(timeIntervalSince1970: Double(revision.messageDate)))
            var header = [revision.author, date].compactMap { $0 }.joined(separator: " · ")
            if item.hasEdits {
                header = (russian ? "История правок › " : "Edit history › ") + header
            }
            return HistoryEntry(.deletedMessage(item.id), index: index + 1, section: 1, .message(header, fermionHistoryText(revision, russian: russian), item.hasEdits),
                                action: { _ in open?(item) })
        }
        return (presentation, entries)
    }
    let signal = combineLatest(queue: .mainQueue(), messages, query.get())
    |> map { result, search -> (ItemListControllerState, (ItemListNodeState, Any)) in
        let (presentation, deleted) = result
        let data = ItemListPresentationData(presentation)
        func tr(_ ru: String, _ en: String) -> String { presentation.strings.baseLanguageCode == "ru" ? ru : en }
        var entries: [HistoryEntry] = []
        if deleted.isEmpty {
            entries.append(HistoryEntry(.placeholder, index: 0, section: 0, .note(tr("Здесь появятся входящие сообщения, которые были загружены на это устройство до удаления.",
                "Incoming messages loaded on this device before deletion will appear here."))))
        } else {
            entries.append(HistoryEntry(.search, index: 0, section: 0, .search(search, tr("Текст, автор или файл", "Text, author or file")), action: { query.set($0) }))
            let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
            entries += deleted.filter { entry in
                guard !term.isEmpty, case let .message(label, text, _) = entry.content else { return true }
                return text.localizedStandardContains(term) || label.localizedStandardContains(term)
            }
            if entries.count == 1 {
                entries.append(HistoryEntry(.placeholder, index: deleted.count + 1, section: 1, .note(tr("Ничего не найдено.", "No matches."))))
            }
        }
        let state = ItemListControllerState(presentationData: data, title: .text(tr("Удалённые сообщения", "Deleted messages")),
            leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: presentation.strings.Common_Back))
        return (state, (ItemListNodeState(presentationData: data, entries: entries, style: .blocks, animateChanges: false), ()))
    }
    let controller = ItemListController(context: context, state: signal)
    open = { [weak controller] item in
        let id = EngineMessage.Id(peerId: peer, namespace: Namespaces.Message.Cloud, id: item.id)
        controller?.push(fermionEditHistoryController(context: context, id: id, current: item.revision, deleted: true))
    }
    return controller
}
