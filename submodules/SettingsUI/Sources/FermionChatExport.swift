import AccountContext
import AlertUI
import Display
import Foundation
import OverlayStatusController
import PresentationDataUtils
import SwiftSignalKit
import TelegramCore
import TelegramStringFormatting
import UIKit

public func fermionPresentChatExport(context: AccountContext, peer: EnginePeer, from source: ViewController,
                                    canExport: @escaping () -> Bool) {
    guard canExport() else { return }
    fermionPresentExport(context: context, scope: .chat(peer), from: source, canExport: canExport)
}

func fermionPresentAccountExport(context: AccountContext, from source: ViewController) {
    fermionPresentExport(context: context, scope: .account, from: source, canExport: { true })
}

private func fermionPresentExport(context: AccountContext, scope: FermionExportScope, from source: ViewController,
                                  timestamps: ClosedRange<Int32>? = nil, remote: Bool = false, canExport: @escaping () -> Bool) {
    let presentation = context.sharedContext.currentPresentationData.with { $0 }
    let russian = presentation.strings.baseLanguageCode == "ru"
    let limits = scope.limits
    let archiveWithMedia = russian ? "ZIP с медиа" : "ZIP with media"
    let mediaMegabytes = FermionExportArchive.maximumMediaBytes / (1024 * 1024)
    let title: String
    let explanation: String
    let formats: [(String, FermionExportFormat)]
    switch scope {
    case .chat:
        title = remote ? (russian ? "Экспорт с сервера" : "Export from server") : (russian ? "Экспорт чата" : "Export chat")
        let count = limits.perChat.formatted(.number.locale(Locale(identifier: russian ? "ru_RU" : "en_US")))
        if remote {
            explanation = russian
                ? "Telegram загрузит до \(count) сообщений чата. В ZIP войдут HTML, JSON и до \(mediaMegabytes) МБ уже загруженных файлов."
                : "Telegram will fetch up to \(count) chat messages. The ZIP includes HTML, JSON, and up to \(mediaMegabytes) MB of downloaded media."
        } else {
            explanation = russian
                ? "До \(count) последних сообщений из кэша. В ZIP войдут HTML, JSON и до \(mediaMegabytes) МБ уже загруженных файлов."
                : "Up to \(count) recent cached messages. The ZIP includes HTML, JSON, and up to \(mediaMegabytes) MB of downloaded media."
        }
        formats = [("HTML", .html), ("JSON", .json), (archiveWithMedia, .archive(includeMedia: true))]
    case .account:
        title = russian ? "Экспорт чатов" : "Export chats"
        explanation = russian
            ? "До \(limits.chats) последних чатов, включая архив, и до \(limits.perChat) сообщений из кэша на чат. ZIP можно сохранить с загруженными файлами."
            : "Up to \(limits.chats) recent chats, including archived chats, and up to \(limits.perChat) cached messages per chat. The ZIP can include downloaded media."
        formats = [(russian ? "ZIP с текстом" : "Text ZIP", .archive(includeMedia: false)), (archiveWithMedia, .archive(includeMedia: true))]
    }

    var actions = formats.map { label, format in
        TextAlertAction(type: .genericAction, title: label, action: { [weak source] in
            guard let source, canExport() else { return }
            fermionRunExport(context: context, scope: scope, format: format, from: source, timestamps: timestamps, remote: remote, canExport: canExport)
        })
    }
    if timestamps == nil {
        actions.append(TextAlertAction(type: .genericAction, title: russian ? "Выбрать период…" : "Choose dates…", action: { [weak source] in
            guard let source, canExport() else { return }
            source.push(fermionExportRangeController(context: context, completion: { rangeController, dates in
                guard canExport() else { return }
                fermionPresentExport(context: context, scope: scope, from: rangeController, timestamps: dates, remote: remote, canExport: canExport)
            }))
        }))
    }
    if case .chat = scope, !remote {
        actions.append(TextAlertAction(type: .genericAction, title: russian ? "Загрузить с сервера…" : "Fetch from server…", action: { [weak source] in
            guard let source, canExport() else { return }
            fermionPresentExport(context: context, scope: scope, from: source, timestamps: timestamps, remote: true, canExport: canExport)
        }))
    }
    actions.append(TextAlertAction(type: .defaultAction, title: presentation.strings.Common_Cancel, action: {}))
    let text: String
    if let timestamps {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        let from = formatter.string(from: Date(timeIntervalSince1970: Double(timestamps.lowerBound)))
        let through = formatter.string(from: Date(timeIntervalSince1970: Double(timestamps.upperBound)))
        text = from + " – " + through + "\n\n" + explanation
    } else {
        text = explanation
    }
    source.present(textAlertController(context: context, title: title, text: text,
        actions: actions, actionLayout: .vertical), in: .window(.root))
}

private func fermionRunExport(context: AccountContext, scope: FermionExportScope, format: FermionExportFormat,
                              from source: ViewController, timestamps: ClosedRange<Int32>?, remote: Bool, canExport: @escaping () -> Bool) {
    let presentation = context.sharedContext.currentPresentationData.with { $0 }
    let russian = presentation.strings.baseLanguageCode == "ru"
    let postbox = context.account.postbox
    let accountId = context.account.peerId
    let exportTitle: String
    let isAccountExport: Bool
    switch scope {
    case let .chat(peer):
        exportTitle = peer.displayTitle(strings: presentation.strings, displayOrder: presentation.nameDisplayOrder)
        isAccountExport = false
    case .account:
        exportTitle = russian ? "Чаты Telegram" : "Telegram Chats"
        isAccountExport = true
    }

    let disposable = MetaDisposable()
    let progress = OverlayStatusController(theme: presentation.theme, type: .loading(cancelled: {
        disposable.dispose()
    }))
    source.present(progress, in: .window(.root))

    let snapshots: Signal<FermionExportSnapshot?, NoError>
    if remote, case let .chat(peer) = scope {
        snapshots = FermionExportSnapshot.fetch(engine: context.engine, peer: peer, account: context.account,
            includeMedia: format.includesMedia, timestamps: timestamps)
    } else {
        snapshots = postbox.transaction { transaction in
            FermionExportSnapshot.read(transaction: transaction, scope: scope, accountId: accountId,
                includeMedia: format.includesMedia, timestamps: timestamps)
        }
    }
    let generate = snapshots
    |> mapToSignal { snapshot -> Signal<FermionExportOutput?, NoError> in
        guard let snapshot else { return .single(nil) }
        let write = Signal<FermionExportOutput?, NoError> { subscriber in
            let cancelled = Atomic(value: false)
            Queue.concurrentDefaultQueue().justDispatch {
                let output = try? FermionExportArchive.write(snapshot: snapshot, format: format, title: exportTitle, russian: russian,
                    titleForPeer: { $0.displayTitle(strings: presentation.strings, displayOrder: presentation.nameDisplayOrder) },
                    account: isAccountExport, resourcePath: { postbox.mediaBox.completedResourcePath(id: $0) },
                    isCancelled: { cancelled.with { $0 } })
                if !cancelled.with({ $0 }) {
                    subscriber.putNext(output)
                    subscriber.putCompletion()
                }
            }
            return ActionDisposable { _ = cancelled.swap(true) }
        }
        return write |> mapToSignal { output in
            guard let output else { return .single(nil) }
            return postbox.transaction { transaction in
                let canShare = snapshot.chats.allSatisfy { chat in
                    guard let peer = transaction.getPeer(chat.peer.id) else { return false }
                    return FermionExportSnapshot.canExport(transaction: transaction, peer: peer, accountId: accountId)
                }
                return canShare ? output : nil
            }
        }
    }

    disposable.set((generate
    |> afterDisposed { [weak progress] in
        Queue.mainQueue().async { [weak progress] in progress?.dismiss() }
    }
    |> deliverOnMainQueue).start(next: { [weak source, weak progress] output in
        progress?.dismiss()
        guard let source, source.isNodeLoaded, source.view.window != nil, canExport(),
              let window = context.sharedContext.mainWindow else { return }
        guard let output else {
            source.present(textAlertController(context: context, title: nil,
                text: russian ? "Не удалось экспортировать историю." : "Couldn’t export the chat history.",
                actions: [TextAlertAction(type: .defaultAction, title: presentation.strings.Common_OK, action: {})]), in: .window(.root))
            return
        }

        let share = UIActivityViewController(activityItems: [output.url], applicationActivities: nil)
        share.popoverPresentationController?.sourceView = source.view
        share.popoverPresentationController?.sourceRect = CGRect(x: source.view.bounds.midX, y: source.view.bounds.midY, width: 1, height: 1)
        share.completionWithItemsHandler = { [output] _, _, _, _ in withExtendedLifetime(output) {} }
        window.presentNative(share)
    }))
}
