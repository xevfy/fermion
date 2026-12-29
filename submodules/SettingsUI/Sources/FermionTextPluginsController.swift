import AccountContext
import AlertUI
import Display
import Foundation
import LegacyMediaPickerUI
import PresentationDataUtils
import TelegramCore
import UIKit

@MainActor
public enum FermionTextPluginsController {
    public static func configure(context: AccountContext, source: ViewController) {
        let presentation = context.sharedContext.currentPresentationData.with { $0 }
        let russian = presentation.strings.baseLanguageCode == "ru"
        let installed = FermionSettings.shared.value(.textPlugins).compactMap(FermionTextPlugin.parse)
        let title = russian ? "Локальные плагины" : "Local plugins"
        let menu = UIAlertController(title: title, message: russian
            ? "JSON-плагины работают с выделенным текстом на устройстве." : "JSON plugins can transform selected text on this device.",
            preferredStyle: .alert)
        for plugin in installed {
            menu.addAction(UIAlertAction(title: plugin.name, style: .default, handler: { [weak menu] _ in
                let remove = UIAlertController(title: plugin.name, message: nil, preferredStyle: .alert)
                remove.addAction(UIAlertAction(title: russian ? "Удалить плагин" : "Remove plugin", style: .destructive, handler: { _ in
                    let current = FermionSettings.shared.value(.textPlugins)
                    FermionSettings.shared.set(.textPlugins, current.filter { FermionTextPlugin.parse($0)?.id != plugin.id })
                }))
                remove.addAction(UIAlertAction(title: presentation.strings.Common_Cancel, style: .cancel))
                fermionAfterAlert(menu) { context.sharedContext.mainWindow?.presentNative(remove) }
            }))
        }
        menu.addAction(UIAlertAction(title: russian ? "Импортировать JSON…" : "Import JSON…", style: .default, handler: { [weak source, weak menu] _ in
            guard let source else { return }
            let picker = legacyICloudFilePicker(theme: presentation.theme, mode: .import, documentTypes: ["public.json"], completion: { [weak source] urls in
                guard let source else { return }
                guard let url = urls.first else { return }
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let data: Data? = {
                    guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
                    defer { try? handle.close() }
                    return try? handle.read(upToCount: FermionTextPlugin.maximumFileBytes + 1)
                }()
                guard let data, let plugin = FermionTextPlugin.parse(data) else {
                    let error = textAlertController(context: context, title: title,
                        text: russian ? "Этот JSON не подходит. Нужен плагин версии 1." : "Choose a version 1 plugin JSON file.",
                        actions: [TextAlertAction(type: .defaultAction, title: presentation.strings.Common_OK, action: {})])
                    source.present(error, in: .window(.root))
                    return
                }
                let cancel = TextAlertAction(type: .genericAction, title: presentation.strings.Common_Cancel, action: {})
                let install = TextAlertAction(type: .defaultAction, title: russian ? "Установить" : "Install", action: {
                    var current = FermionSettings.shared.value(.textPlugins).filter { FermionTextPlugin.parse($0)?.id != plugin.id }
                    guard current.count < FermionTextPlugin.maximumInstalled else {
                        show(context: context, title: title, text: russian ? "Достигнут лимит установленных плагинов." : "The installed plugin limit has been reached.")
                        return
                    }
                    current.append(data)
                    FermionSettings.shared.set(.textPlugins, current)
                })
                let confirm = textAlertController(context: context, title: plugin.name,
                    text: russian ? "Установить локальный плагин?" : "Install this local plugin?", actions: [cancel, install])
                source.present(confirm, in: .window(.root))
            })
            fermionAfterAlert(menu) { source.present(picker, in: .window(.root)) }
        }))
        menu.addAction(UIAlertAction(title: presentation.strings.Common_Cancel, style: .cancel))
        context.sharedContext.mainWindow?.presentNative(menu)
    }

    public static func present(context: AccountContext, selectedText: String) {
        let presentation = context.sharedContext.currentPresentationData.with { $0 }
        let russian = presentation.strings.baseLanguageCode == "ru"
        let plugins = FermionSettings.shared.value(.textPlugins).compactMap(FermionTextPlugin.parse)
        guard !plugins.isEmpty else { return }
        let menu = UIAlertController(title: russian ? "Применить плагин" : "Apply plugin", message: nil, preferredStyle: .alert)
        for plugin in plugins {
            menu.addAction(UIAlertAction(title: plugin.name, style: .default, handler: { [weak menu] _ in
                fermionAfterAlert(menu) {
                    guard let result = plugin.run(selectedText), !result.isEmpty else {
                        show(context: context, title: plugin.name, text: russian ? "Нет результата для этого фрагмента." : "This excerpt produced no result.")
                        return
                    }
                    show(context: context, title: plugin.name, text: result, copy: true)
                }
            }))
        }
        menu.addAction(UIAlertAction(title: presentation.strings.Common_Cancel, style: .cancel))
        context.sharedContext.mainWindow?.presentNative(menu)
    }

    private static func show(context: AccountContext, title: String, text: String, copy: Bool = false) {
        let strings = context.sharedContext.currentPresentationData.with { $0.strings }
        let alert = UIAlertController(title: title, message: text, preferredStyle: .alert)
        if copy {
            alert.addAction(UIAlertAction(title: strings.Conversation_ContextMenuCopy, style: .default, handler: { _ in
                UIPasteboard.general.setItems([["public.utf8-plain-text": text]], options: [.localOnly: true])
            }))
        }
        alert.addAction(UIAlertAction(title: strings.Common_OK, style: .cancel))
        context.sharedContext.mainWindow?.presentNative(alert)
    }
}
