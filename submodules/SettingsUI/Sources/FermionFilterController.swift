import AccountContext
import Display
import ItemListUI
import PresentationDataUtils
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import UIKit

private struct FilterEntry: ItemListNodeEntry {
    enum Content: Equatable {
        case action(String, Bool)
        case link(String, String)
        case toggle(String, Bool)
        case input(String, String)
        case note(String)
    }
    let stableId: Int32
    let section: ItemListSectionId
    let content: Content
    let handler: (String) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.stableId == rhs.stableId && lhs.section == rhs.section && lhs.content == rhs.content
    }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.stableId < rhs.stableId }

    func item(presentationData data: ItemListPresentationData, arguments: Any) -> ListViewItem {
        let handle = self.handler
        switch content {
        case let .action(title, destructive):
            return ItemListActionItem(presentationData: data, systemStyle: .glass, title: title, kind: destructive ? .destructive : .generic, alignment: .natural, sectionId: section, style: .blocks, action: { handle("") })
        case let .link(title, value):
            return ItemListDisclosureItem(presentationData: data, systemStyle: .glass, title: title, label: value, labelStyle: .text, sectionId: section, style: .blocks, disclosureStyle: .arrow, action: { handle("") })
        case let .toggle(title, enabled):
            return ItemListSwitchItem(presentationData: data, systemStyle: .glass, title: title, value: enabled, sectionId: section, style: .blocks, updated: { handle($0 ? "1" : "0") })
        case let .input(value, placeholder):
            return ItemListSingleLineInputItem(presentationData: data, systemStyle: .glass, title: NSAttributedString(string: ""), text: value, placeholder: placeholder, type: .regular(capitalization: false, autocorrection: false), spacing: 0, sectionId: section, textUpdated: handle, action: {})
        case let .note(text):
            return ItemListTextItem(presentationData: data, text: .plain(text), sectionId: section)
        }
    }
}

private final class FilterEditor {
    var draft: FermionFilterRule?
    var notice: String?
    weak var controller: ItemListController?
    let updates = ValuePromise<Int>(0, ignoreRepeated: false)
    func refresh() { updates.set(0) }

    func change(_ update: (inout FermionFilterRule) -> Void) {
        guard var rule = draft else { return }
        update(&rule)
        draft = rule
        notice = nil
        refresh()
    }
}

public func fermionFiltersController(context: AccountContext, editing: FermionFilterRule? = nil) -> ViewController {
    let store = FermionFilterEngine.shared
    let editor = FilterEditor()
    editor.draft = editing
    let signal = combineLatest(queue: .mainQueue(), context.sharedContext.presentationData, store.settings.signal(.filtersEnabled), store.settings.signal(FermionFilterEngine.rulesKey), editor.updates.get())
    |> map { presentation, enabled, json, _ -> (ItemListControllerState, (ItemListNodeState, Any)) in
        let data = ItemListPresentationData(presentation)
        func t(_ ru: String, _ en: String) -> String { presentation.strings.baseLanguageCode == "ru" ? ru : en }
        let rules = FermionFilterEngine.decode(json) ?? []
        var rows: [FilterEntry] = []
        func row(_ id: Int32, _ group: Int32, _ content: FilterEntry.Content, _ handler: @escaping (String) -> Void = { _ in }) {
            rows.append(FilterEntry(stableId: id, section: group, content: content, handler: handler))
        }
        let title: String
        var done: ItemListNavigationButton?
        if let rule = editor.draft {
            title = t("Правило", "Rule")
            let existing = rules.firstIndex { $0.id == rule.id }
            let valid = rule.isValid
            done = ItemListNavigationButton(content: .icon(.done), style: .bold, enabled: valid, action: {
                guard let draft = editor.draft else { return }
                var updated = store.rules
                if let index = updated.firstIndex(where: { $0.id == draft.id }) {
                    updated[index] = draft
                } else {
                    updated.append(draft)
                }
                if store.save(updated) { editor.controller?.dismiss() }
            })
            row(0, 0, .input(rule.pattern, t("Слово, фраза или выражение", "Word, phrase or expression"))) { value in
                editor.change { $0.pattern = value }
            }
            row(1, 0, .toggle(t("Регулярное выражение", "Regular expression"), rule.isRegex)) { value in
                editor.change { $0.isRegex = value == "1" }
            }
            if !valid {
                row(2, 0, .note(t("Укажите текст до 256 символов, проверьте выражение и ID чата.", "Check the pattern (up to 256 characters) and the chat ID.")))
            }
            let scopes = FermionFilterRule.Scope.allCases
            let scope = scopes.firstIndex(of: rule.scope) ?? 0
            let scopeTitles = [t("Все чаты", "All chats"), t("Пользователь", "User"), t("Группа", "Group"), t("Канал или супергруппа", "Channel or supergroup")]
            row(3, 1, .link(t("Где", "Scope"), scopeTitles[scope])) { _ in
                editor.change { $0.scope = scopes[(scope + 1) % scopes.count] }
            }
            if rule.scope != .all {
                row(4, 1, .input(rule.peerId, t("ID из профиля", "ID from profile"))) { value in
                    editor.change { $0.peerId = value.trimmingCharacters(in: .whitespacesAndNewlines) }
                }
            }
            let kinds = FermionFilterRule.Kind.allCases
            let kind = kinds.firstIndex(of: rule.kind) ?? 0
            let kindTitles = [t("Любые", "Any"), t("Текст", "Text"), t("Медиа", "Media")]
            row(5, 1, .link(t("Сообщения", "Messages"), kindTitles[kind])) { _ in
                editor.change { $0.kind = kinds[(kind + 1) % kinds.count] }
            }
            row(6, 1, .note(t("Нажмите на строку, чтобы сменить вариант.", "Tap a row to cycle through options.")))
            row(7, 2, .toggle(t("Включено", "Enabled"), rule.enabled)) { value in editor.change { $0.enabled = value == "1" } }
            row(8, 2, .toggle(t("Проверять кнопки", "Match buttons"), rule.matchButtons)) { value in editor.change { $0.matchButtons = value == "1" } }
            row(9, 2, .toggle(t("Только совпадения", "Only matches"), rule.reversed)) { value in editor.change { $0.reversed = value == "1" } }
            row(10, 2, .note(t("Обычные правила скрывают совпадения. В режиме «Только совпадения» остаются сообщения, подходящие хотя бы под одно такое правило. Скрытие имеет приоритет.", "Regular rules hide matches. Only matches keeps messages matching at least one allow rule. Hide rules take priority.")))
            if let existing {
                if existing > 0 {
                    row(11, 3, .action(t("Поднять выше", "Move up"), false)) { _ in
                        var current = store.rules
                        if let i = current.firstIndex(where: { $0.id == rule.id }), i > 0 {
                            current.swapAt(i, i-1)
                            store.save(current)
                        }
                    }
                }
                row(12, 3, .action(t("Удалить правило", "Delete rule"), true)) { _ in
                    let alert = textAlertController(context: context, title: t("Удалить правило?", "Delete rule?"), text: rule.pattern, actions: [
                        TextAlertAction(type: .genericAction, title: presentation.strings.Common_Cancel, action: {}),
                        TextAlertAction(type: .destructiveAction, title: presentation.strings.Common_Delete, action: {
                            store.save(store.rules.filter { $0.id != rule.id })
                            editor.controller?.dismiss()
                        })
                    ])
                    editor.controller?.present(alert, in: .window(.root))
                }
            }
        } else {
            title = t("Фильтры", "Filters")
            row(0, 0, .toggle(t("Фильтровать сообщения", "Filter messages"), enabled)) { store.settings.set(.filtersEnabled, $0 == "1") }
            row(1, 0, .note(t("Скрывает входящие сообщения в истории на этом устройстве для всех аккаунтов. Поиск, уведомления и счётчики не меняются.", "Hides incoming messages in local chat history across accounts. Search, notifications and counters are unchanged.")))
            if rules.count < FermionFilterEngine.limit {
                row(2, 1, .action(t("Добавить правило", "Add rule"), false)) { _ in
                    editor.controller?.push(fermionFiltersController(context: context, editing: FermionFilterRule()))
                }
            }
            for (index, rule) in rules.enumerated() {
                let detail = rule.enabled ? (rule.scope == .all ? t("Все", "All") : rule.peerId) : t("Выкл.", "Off")
                row(Int32(10 + index), 1, .link(rule.pattern, detail)) { _ in
                    editor.controller?.push(fermionFiltersController(context: context, editing: rule))
                }
            }
            row(200, 2, .action(t("Скопировать JSON", "Copy JSON"), false)) { _ in
                UIPasteboard.general.string = json
                editor.notice = t("Список скопирован.", "List copied.")
                editor.refresh()
            }
            row(201, 2, .action(t("Добавить из буфера", "Import from clipboard"), false)) { _ in
                guard let string = UIPasteboard.general.string, var imported = FermionFilterEngine.decode(string), !imported.isEmpty, imported.count + rules.count <= FermionFilterEngine.limit else {
                    editor.notice = t("Проверьте JSON. Допустимо до 100 правил.", "Check the JSON. Limit of 100 rules.")
                    editor.refresh()
                    return
                }
                for i in imported.indices {
                    imported[i].id = UUID()
                    imported[i].enabled = false
                }
                store.save(rules + imported)
                editor.notice = t("Правила добавлены выключенными. Проверьте их перед включением.", "Imported rules are off. Review before enabling.")
                editor.refresh()
            }
            if let notice = editor.notice { row(202, 2, .note(notice)) }
        }
        let controller = ItemListControllerState(presentationData: data, title: .text(title), leftNavigationButton: nil, rightNavigationButton: done, backNavigationButton: ItemListBackButton(title: presentation.strings.Common_Back))
        return (controller, (ItemListNodeState(presentationData: data, entries: rows, style: .blocks, animateChanges: false), editor))
    }
    let controller = ItemListController(context: context, state: signal)
    editor.controller = controller
    return controller
}
