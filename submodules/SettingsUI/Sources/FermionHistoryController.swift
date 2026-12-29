import AccountContext
import AlertUI
import Display
import ItemListUI
import LegacyMediaPickerUI
import PresentationDataUtils
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import UIKit

private struct FermionHistorySetting: ItemListNodeEntry {
    enum Content: Equatable {
        case toggle(String, Bool)
        case retention(String, String)
        case disclosure(String, String)
        case message(String, String)
        case clear(String)
        case transfer(String)
        case note(String)
    }

    let stableId: Int
    let order: Int?
    let content: Content
    let action: (Bool) -> Void

    init(stableId: Int, order: Int? = nil, content: Content, action: @escaping (Bool) -> Void) {
        self.stableId = stableId
        self.order = order
        self.content = content
        self.action = action
    }

    var section: ItemListSectionId {
        if self.order != nil { return 0 }
        switch content {
        case .transfer: return 2
        case .clear: return 1
        default: return stableId == 6 ? 1 : 0
        }
    }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.stableId == rhs.stableId && lhs.order == rhs.order && lhs.content == rhs.content }
    static func < (lhs: Self, rhs: Self) -> Bool { (lhs.order ?? lhs.stableId) < (rhs.order ?? rhs.stableId) }

    func item(presentationData data: ItemListPresentationData, arguments: Any) -> ListViewItem {
        switch content {
        case let .toggle(title, enabled):
            return ItemListSwitchItem(presentationData: data, systemStyle: .glass, title: title, value: enabled, sectionId: section,
                                      style: .blocks, updated: action)
        case let .retention(title, value), let .disclosure(title, value):
            return ItemListDisclosureItem(presentationData: data, systemStyle: .glass, title: title, label: value, labelStyle: .text,
                                          sectionId: section, style: .blocks, disclosureStyle: .arrow, action: { action(true) })
        case let .message(label, text):
            return ItemListTextWithLabelItem(presentationData: data, label: label, text: text, style: .blocks,
                labelColor: .accent, enabledEntityTypes: [], multiline: true, sectionId: section, action: nil)
        case let .transfer(title):
            return ItemListActionItem(presentationData: data, systemStyle: .glass, title: title, kind: .generic,
                alignment: .natural, sectionId: section, style: .blocks, action: { action(true) })
        case let .clear(title):
            return ItemListActionItem(presentationData: data, systemStyle: .glass, title: title, kind: .destructive,
                                      alignment: .natural, sectionId: section, style: .blocks, action: { action(true) })
        case let .note(text):
            return ItemListTextItem(presentationData: data, text: .plain(text), sectionId: section)
        }
    }
}

public func fermionHistorySettingsController(context: AccountContext) -> ViewController {
    let settings = FermionSettings.shared
    let history = FermionHistoryStore.shared
    let account = context.account.peerId
    let busy = ValuePromise<Bool>(false, ignoreRepeated: true)
    var present: ((ViewController) -> Void)?
    var push: ((ViewController) -> Void)?
    let signal = combineLatest(queue: .mainQueue(), context.sharedContext.presentationData,
                               settings.signal(.historyRetentionDays), history.counts(account: account), busy.get())
    |> map { presentation, days, counts, transferring -> (ItemListControllerState, (ItemListNodeState, Any)) in
        let data = ItemListPresentationData(presentation)
        func tr(_ ru: String, _ en: String) -> String { presentation.strings.baseLanguageCode == "ru" ? ru : en }
        let summary: String
        if let counts {
            summary = tr("Правок — \(counts.edits) · Удалённых — \(counts.deleted)", "Edits · \(counts.edits)    Deleted · \(counts.deleted)")
        } else {
            summary = tr("Не удалось открыть историю.", "Couldn’t open history.")
        }
        func showResult(_ message: String) {
            present?(textAlertController(context: context, title: nil, text: message,
                actions: [TextAlertAction(type: .defaultAction, title: presentation.strings.Common_OK, action: {})]))
        }
        var entries = [
            FermionHistorySetting(stableId: -1, content: .disclosure(tr("Закрытые чаты", "Closed chats"), ""), action: { _ in
                push?(fermionClosedChatsController(context: context))
            }),
            FermionHistorySetting(stableId: 2, content: .retention(tr("Срок хранения", "Keep history"), tr("\(days) дн.", "\(days) days")), action: { _ in
                let actions = [7, 30, 90].map { days in
                    TextAlertAction(type: .genericAction, title: tr("\(days) дн.", "\(days) days"), action: { settings.set(.historyRetentionDays, days) })
                } + [TextAlertAction(type: .defaultAction, title: presentation.strings.Common_Cancel, action: {})]
                present?(textAlertController(context: context, title: tr("Срок хранения", "Keep history"), text: tr("Записи старше выбранного срока будут удалены для всех аккаунтов.", "Older entries will be erased for all accounts."), actions: actions, actionLayout: .vertical))
            }),
            FermionHistorySetting(stableId: 4, content: .note(tr("Сохранение действует для всех аккаунтов на устройстве с момента включения. Зажми сообщение, чтобы увидеть правки, или аватар чата, чтобы открыть удалённые входящие. Секретные, защищённые и исчезающие сообщения, а также сами файлы не сохраняются.",
                                                                "Saving starts when enabled for all accounts on this device. Hold a message for its edit history or the chat avatar for deleted incoming messages. Secret, protected and disappearing messages and attachment files are excluded.")), action: { _ in }),
            FermionHistorySetting(stableId: 5, content: .clear(tr("Очистить историю этого аккаунта", "Clear this account’s history")), action: { _ in
                present?(textAlertController(context: context, title: tr("Очистить историю?", "Clear history?"),
                    text: tr("Сохранённые правки, удалённые сообщения и история закрытых чатов этого аккаунта будут стёрты с устройства.", "Saved edits, deleted messages and closed chat history for this account will be erased from this device."),
                    actions: [
                        TextAlertAction(type: .genericAction, title: presentation.strings.Common_Cancel, action: {}),
                        TextAlertAction(type: .destructiveAction, title: tr("Очистить", "Clear"), action: {
                            let _ = (FermionHistoryStore.shared.clear(account: context.account.peerId) |> deliverOnMainQueue).startStandalone(next: { ok in
                                let message = ok ? tr("История очищена.", "History cleared.") : tr("Не удалось очистить историю.", "Couldn’t clear history.")
                                present?(textAlertController(context: context, title: nil, text: message,
                                                            actions: [.init(type: .defaultAction, title: presentation.strings.Common_OK, action: {})]))
                            })
                        })
                    ]))
            }),
            FermionHistorySetting(stableId: 6, content: .note(summary), action: { _ in })
        ]
        if transferring {
            entries.append(FermionHistorySetting(stableId: 7, content: .transfer(tr("Обработка архива…", "Processing archive…")), action: { _ in }))
        } else {
            entries.append(FermionHistorySetting(stableId: 7, content: .transfer(tr("Сохранить архив в Файлы", "Save archive to Files")), action: { _ in
                let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
                do {
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
                } catch {
                    showResult(tr("Не удалось создать архив.", "Couldn’t create the archive."))
                    return
                }
                let destination = directory.appendingPathComponent("Fermion-History.sqlite")
                busy.set(true)
                let _ = (history.exportHistory(account: account, destination: destination) |> deliverOnMainQueue).startStandalone(next: { ok in
                    busy.set(false)
                    guard ok else {
                        try? FileManager.default.removeItem(at: directory)
                        showResult(tr("Не удалось создать архив.", "Couldn’t create the archive."))
                        return
                    }
                    present?(legacyICloudFilePicker(theme: presentation.theme, mode: .export, url: destination, dismissed: {
                        try? FileManager.default.removeItem(at: directory)
                    }, completion: { _ in }))
                })
            }))
            entries.append(FermionHistorySetting(stableId: 8, content: .transfer(tr("Импортировать архив", "Import archive")), action: { _ in
                present?(legacyICloudFilePicker(theme: presentation.theme, mode: .default, completion: { urls in
                    guard let archive = urls.first, archive.pathExtension.lowercased() == "sqlite" else {
                        if !urls.isEmpty { showResult(tr("Выбери архив Fermion .sqlite.", "Select a Fermion .sqlite archive.")) }
                        return
                    }
                    busy.set(true)
                    let _ = (history.importHistory(account: account, archive: archive) |> deliverOnMainQueue).startStandalone(next: { ok in
                        busy.set(false)
                        showResult(ok
                            ? tr("Архив импортирован.", "Archive imported.")
                            : tr("Не удалось прочитать архив для этого аккаунта.", "Couldn’t read an archive for this account."))
                    })
                }))
            }))
        }
        let state = ItemListControllerState(presentationData: data, title: .text(tr("Хранилище и архивы", "Storage and archives")),
                                            leftNavigationButton: nil, rightNavigationButton: nil,
                                            backNavigationButton: ItemListBackButton(title: presentation.strings.Common_Back))
        return (state, (ItemListNodeState(presentationData: data, entries: entries, style: .blocks, animateChanges: false), ()))
    }
    let controller = ItemListController(context: context, state: signal)
    present = { [weak controller] child in controller?.present(child, in: .window(.root)) }
    push = { [weak controller] child in controller?.push(child) }
    return controller
}

public func fermionHistoryText(_ revision: FermionHistoryStore.Revision, russian: Bool) -> String {
    var lines = revision.text.isEmpty ? [] : [revision.text]
    for attachment in revision.attachments {
        switch attachment.kind {
        case "photo": lines.append(russian ? "Фото" : "Photo")
        case "video": lines.append(attachment.name ?? (russian ? "Видео" : "Video"))
        case "link": if lines.isEmpty { lines.append(russian ? "Ссылка" : "Link") }
        default: lines.append(attachment.name ?? (russian ? "Файл" : "File"))
        }
    }
    return lines.joined(separator: "\n")
}

private func fermionClosedChatsController(context: AccountContext) -> ViewController {
    var open: ((FermionHistoryStore.ClosedChat, String) -> Void)?
    let signal = combineLatest(queue: .mainQueue(), context.sharedContext.presentationData,
        FermionHistoryStore.shared.closedChats(account: context.account.peerId))
    |> map { presentation, chats -> (ItemListControllerState, (ItemListNodeState, Any)) in
        let data = ItemListPresentationData(presentation)
        let russian = presentation.strings.baseLanguageCode == "ru"
        var entries = chats.enumerated().map { index, chat in
            let title = chat.title ?? String(chat.peerId.id._internalGetInt64Value())
            return FermionHistorySetting(stableId: Int(chat.peerId.toInt64()), order: index, content: .disclosure(title, String(chat.count)), action: { _ in open?(chat, title) })
        }
        if entries.isEmpty {
            entries.append(FermionHistorySetting(stableId: 0, content: .note(russian
                ? "Здесь появятся сообщения, загруженные на это устройство до исключения из группы или канала."
                : "Messages already loaded on this device when you were removed from a group or channel appear here."), action: { _ in }))
        }
        let state = ItemListControllerState(presentationData: data, title: .text(russian ? "Закрытые чаты" : "Closed chats"),
            leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: presentation.strings.Common_Back))
        return (state, (ItemListNodeState(presentationData: data, entries: entries, style: .blocks, animateChanges: false), ()))
    }
    let controller = ItemListController(context: context, state: signal)
    open = { [weak controller] chat, title in
        controller?.push(fermionClosedChatMessagesController(context: context, chat: chat, title: title))
    }
    return controller
}

private func fermionClosedChatMessagesController(context: AccountContext, chat: FermionHistoryStore.ClosedChat, title: String) -> ViewController {
    let signal = combineLatest(queue: .mainQueue(), context.sharedContext.presentationData,
        FermionHistoryStore.shared.closedChatMessages(account: context.account.peerId, peer: chat.peerId))
    |> map { presentation, messages -> (ItemListControllerState, (ItemListNodeState, Any)) in
        let russian = presentation.strings.baseLanguageCode == "ru"
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        let data = ItemListPresentationData(presentation)
        var entries: [FermionHistorySetting] = messages.enumerated().map { index, message in
            let revision = message.revision
            let date = formatter.string(from: Date(timeIntervalSince1970: Double(revision.messageDate)))
            let label = [revision.author, date].compactMap { $0 }.joined(separator: " · ")
            return FermionHistorySetting(stableId: Int(message.id), order: index, content: .message(label, fermionHistoryText(revision, russian: russian)), action: { _ in })
        }
        if entries.isEmpty {
            entries.append(FermionHistorySetting(stableId: 0, content: .note(russian ? "В архиве нет сообщений." : "This archive is empty."), action: { _ in }))
        }
        let state = ItemListControllerState(presentationData: data, title: .text(title),
            leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: presentation.strings.Common_Back))
        return (state, (ItemListNodeState(presentationData: data, entries: entries, style: .blocks, animateChanges: false), ()))
    }
    return ItemListController(context: context, state: signal)
}
