import SwiftSignalKit
import TelegramCore
import UIKit

enum FermionMenuPage: String, CaseIterable {
    case main, privacy, chats, history, media, appearance, navigation, connection, tools, integrations, about
    case ghost, screenshots, search
    case contextMenu = "message-menu"

    static let hasNotificationService: Bool = {
        guard let directory = Bundle.main.builtInPlugInsURL,
              let extensions = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            return false
        }
        return extensions.contains { url in
            guard url.pathExtension == "appex", let bundle = Bundle(url: url),
                  let settings = bundle.object(forInfoDictionaryKey: "NSExtension") as? [String: Any] else { return false }
            return settings["NSExtensionPointIdentifier"] as? String == "com.apple.usernotifications.service"
        }
    }()

    func title(russian: Bool) -> String {
        switch self {
        case .main: return "Fermion"
        case .privacy: return russian ? "Приватность" : "Privacy"
        case .history: return russian ? "История сообщений" : "Message history"
        case .connection: return russian ? "Подключение" : "Connection"
        case .tools: return russian ? "Инструменты" : "Tools"
        case .screenshots: return russian ? "Снимки сообщений" : "Message screenshots"
        case .search: return russian ? "Поиск" : "Search"
        case .appearance: return russian ? "Внешний вид" : "Appearance"
        case .navigation: return russian ? "Навигация" : "Navigation"
        case .chats: return russian ? "Чаты и сообщения" : "Chats and Messages"
        case .contextMenu: return russian ? "Меню сообщения" : "Message Menu"
        case .media: return russian ? "Медиа и камера" : "Media and camera"
        case .integrations: return russian ? "Интеграции" : "Integrations"
        case .ghost: return russian ? "Невидимка" : "Ghost Mode"
        case .about: return russian ? "О Fermion" : "About Fermion"
        }
    }

    var parent: Self? {
        switch self {
        case .ghost: return .privacy
        case .screenshots: return .tools
        case .contextMenu: return .chats
        default: return nil
        }
    }
}

// This exception applies only to gestures in a chat. It is not a fifth protection.
extension FermionKey where Value == Bool {
    static let ghostReadOnInteract = FermionKey("ghostReadOnInteract", false)
}

extension FermionKey where Value == Bool {
    static let animateFermionEmblem = FermionKey("animateFermionEmblem", true)
    static let fermionListSeparators = FermionKey("fermionListSeparators", true)
    static let fermionListOutline = FermionKey("fermionListOutline", false)
    static let fermionHeaderBlur = FermionKey("fermionHeaderBlur", false)
    static let fermionCascade = FermionKey("fermionCascade", false)
}

extension FermionKey where Value == Int {
    static let fermionListStyle = FermionKey("fermionListStyle", 0)
    static let fermionEmblemFinish = FermionKey("fermionEmblemFinish", 0)
}

public extension FermionSettings {
    var readOnInteraction: Bool {
        self.suppressMessageReads && self.value(.ghostReadOnInteract)
    }
}

struct FermionMenuCatalog {
    static let version = "0.4.0"
    struct Group {
        let rows: [Row]
        let header: String?
        let footer: String?

        init(_ rows: [Row], header: String? = nil, footer: String? = nil) {
            self.rows = rows
            self.header = header
            self.footer = footer
        }
    }

    enum Destination {
        case page(FermionMenuPage), filters, lolz, project, toggle(FermionKey<Bool>), info
        case history, marker, reset
        case result(FermionMenuPage, String)
        case accountExport
        case textAssistant
        case textPlugins
        case proxySubscription
        case proxyRule(FermionProxyRuleNetwork)
        case codeFont
        case appIcon
        case listStyle
        case emblemFinish
    }
    struct Row {
        var id: String {
            switch destination {
            case let .page(page): return "page." + page.rawValue
            case let .toggle(key): return key.name
            case let .proxyRule(network): return network.preference.name
            case let .result(_, id): return id
            case .info: return "info." + title
            case .marker: return "marker"
            case .filters: return "filters"
            case .lolz: return "lolz"
            case .project: return "project"
            case .history: return "history"
            case .accountExport: return "accountExport"
            case .textAssistant: return "textAssistant"
            case .textPlugins: return "textPlugins"
            case .proxySubscription: return "proxySubscription"
            case .codeFont: return "codeFont"
            case .appIcon: return "appIcon"
            case .listStyle: return "listStyle"
            case .emblemFinish: return "emblemFinish"
            case .reset: return "reset"
            }
        }

        var choice: FermionKey<Int>? {
            switch destination {
            case let .proxyRule(network): return network.preference
            case .codeFont: return .customMonoFont
            case .listStyle: return .fermionListStyle
            case .emblemFinish: return .fermionEmblemFinish
            case .marker: return .deletedMarkerStyle
            default: return nil
            }
        }

        var parentSwitch: FermionKey<Bool>? {
            switch id {
            case "marker": return .saveDeletedHistory
            case FermionKey<Bool>.ghostReadOnInteract.name: return .ghostDontReadMessages
            case FermionKey<Bool>.ghostAutoOffline.name, FermionKey<Bool>.ghostStealthSend.name: return .ghostDontSendOnline
            default: return nil
            }
        }

        var aliases: [String] {
            switch id {
            case "fermion.showPeerId": return ["Peer ID", "User ID"]
            case "fermion.confirmCalls": return ["Звонки", "Confirm calls"]
            case "fermion.confirmStickers": return ["Confirm actions", "Подтверждение действий"]
            case "fermion.ghostDontSendOnline": return ["Статус в сети"]
            case "fermion.hideFolderCounters": return ["Chats & Folders", "Чаты и папки"]
            case "proxySubscription": return ["VPN", "MTProto", "SOCKS5", "VLESS", "HWID", "Подписка на прокси"]
            case "history": return ["Срок хранения", "Закрытые чаты", "Очистить", "Импорт", "Retention", "Closed chats", "Import"]
            case "filters": return ["Regex", "Правила", "Скрыть сообщения"]
            case "page.ghost": return ["Инкогнито", "Invisible", "Stealth"]
            case "page.screenshots": return ["Скриншот", "Скрин", "Screenshot"]
            case "fermion.saveDeletedHistory": return ["Антиудаление", "Удалённые сообщения", "Anti-delete", "Deleted messages"]
            case "fermion.saveTtlMedia": return ["TTL", "Таймер", "Фото с таймером", "Timed videos"]
            case "fermion.bypassNoForwards": return ["Пересылка", "Скачать", "Forward", "Download"]
            case "fermion.prefer60FpsRoundVideo": return ["60 FPS", "60 кадров"]
            default: return []
            }
        }

        let title: String
        let destination: Destination
        let value: String
        let subtitle: String?
        init(_ title: String, _ destination: Destination, _ value: String = "", subtitle: String? = nil) {
            self.title = title
            self.destination = destination
            self.value = value
            self.subtitle = subtitle
        }
    }

    static func markers(russian: Bool) -> [String] {
        russian ? ["Скрыть", "Полупрозрачно", "Со временем"] : ["Hidden", "Faded", "With time"]
    }

    static func groups(_ page: FermionMenuPage, russian: Bool) -> [Group] {
        var groups: [Group] = []
        func section(_ rows: [Row], header: String? = nil, footer: String? = nil) {
            groups.append(Group(rows, header: header, footer: footer))
        }
        func t(_ ru: String, _ en: String) -> String { russian ? ru : en }
        func link(_ page: FermionMenuPage, _ value: String = "") -> Row {
            Row(page.title(russian: russian), .page(page), value)
        }
        let project = Row("GitHub", .project, "xevfy/fermion")
        switch page {
        case .main:
            section([link(.privacy), link(.chats), link(.history), link(.media)])
            section([link(.appearance), link(.navigation), link(.connection)])
            section([link(.tools), link(.integrations)])
            section([link(.about)])
        case .search:
            break
        case .privacy:
            section([link(.ghost)])
            section([
                Row(t("Скрыть номер телефона", "Hide phone number"), .toggle(.hidePhoneNumber)),
                Row(t("Показывать ID", "Show numeric ID"), .toggle(.showPeerId))
            ], header: t("Профиль", "Profile"), footer: t("Нажмите на ID в профиле, чтобы скопировать его.", "Tap an ID in a profile to copy it."))
            section([Row(t("Снимки экрана в секретных чатах", "Screenshots in Secret Chats"), .toggle(.allowSecretScreenshots))],
                footer: t("Разрешает снимки обычной переписки в секретных чатах и отключает уведомления о снимках в них.",
                          "Allows screenshots of regular Secret Chat messages and turns off screenshot notices in those chats."))
        case .connection:
            section([Row(t("Прокси-подписка", "Proxy subscription"), .proxySubscription)])
            section([
                Row(t("Параллельная загрузка файлов", "Parallel file transfers"), .toggle(.networkSpeedBoost))
            ], header: t("Подключение", "Connection"),
                footer: t("Параллельная загрузка повышает число одновременных запросов для новых передач больших файлов.",
                          "Parallel file transfers use more concurrent requests for new large file transfers."))
            section(FermionProxyRuleNetwork.allCases.map { Row($0.title(russian: russian), .proxyRule($0)) },
                header: t("Правила прокси", "Proxy rules"),
                footer: t("Правила применяются к Telegram при смене сети. Для VPN правило срабатывает, когда системный маршрут проходит через туннель.",
                          "Rules apply to Telegram on network changes. The VPN rule applies when the system route uses a tunnel."))
        case .appearance:
            section([Row(t("Иконка приложения", "App icon"), .appIcon)])
            section([
                Row(t("Широкие сообщения", "Wider messages"), .toggle(.wideMessages)),
                Row(t("Простые цитаты", "Simple quotes"), .toggle(.simpleQuotes))
            ], header: t("Сообщения", "Messages"))
            section([
                Row(t("Единая тема чатов", "Use app theme in all chats"), .toggle(.disableChatThemes)),
                Row(t("Шрифт кода", "Code font"), .codeFont)
            ], header: t("Оформление чатов", "Chat appearance"),
                footer: t("Единая тема заменяет индивидуальное оформление чатов на этом устройстве.",
                          "The app theme overrides individual chat styles on this device."))
            section([
                Row(t("Цвет эмблемы", "Emblem finish"), .emblemFinish),
                Row(t("Форма секций", "Section shape"), .listStyle),
                Row(t("Разделители строк", "Row separators"), .toggle(.fermionListSeparators)),
                Row(t("Контур секций", "Section outlines"), .toggle(.fermionListOutline)),
                Row(t("Размытие под заголовком", "Blur behind title"), .toggle(.fermionHeaderBlur)),
                Row(t("Каскадное появление секций", "Cascade sections"), .toggle(.fermionCascade)),
                Row(t("Анимация эмблемы", "Animate Fermion emblem"), .toggle(.animateFermionEmblem))
            ], header: t("Меню Fermion", "Fermion menu"))
        case .navigation:
            section([
                Row(t("Скрыть «Все чаты»", "Hide “All Chats”"), .toggle(.hideAllChatsTab)),
                Row(t("Скрыть счётчики папок", "Hide folder counters"), .toggle(.hideFolderCounters))
            ], header: t("Папки", "Folders"),
                footer: t("Вкладка «Все чаты» скроется, только если есть другие папки.", "“All Chats” stays visible until you create a folder."))
            section([Row(t("Скрыть архив", "Hide archive"), .toggle(.hideArchive))], header: t("Список чатов", "Chat list"),
                footer: t("Потяните список чатов вниз, чтобы открыть скрытый архив.", "Pull down the chat list to reveal the archive."))
        case .chats:
            section([link(.contextMenu)])
            section([Row(t("Копирование и сохранение", "Copy and save"), .toggle(.bypassNoForwards))], header: t("Ограничения чата", "Chat restrictions"),
                footer: t("Для сообщений в группах и каналах. Защищённый текст пересылается от вашего имени. Сообщения с таймером исключены.",
                          "Applies to messages in groups and channels. Protected text is sent under your name. Timed messages are excluded."))
            section([
                Row(t("Больше недавних стикеров", "More recent stickers"), .toggle(.extendedRecentStickers)),
                Row(t("Скрыть стикер приветствия", "Hide greeting sticker"), .toggle(.hideGreetingStickers))
            ], header: t("Стикеры", "Stickers"),
                footer: t("В клавиатуре может быть до 60 недавних стикеров. Дополнительные сохраняются на этом устройстве.",
                          "The keyboard can show up to 60 recent stickers. Extra entries stay on this device."))
            section([
                Row(t("Отправка стикеров", "Send stickers"), .toggle(.confirmStickers)),
                Row(t("Отправка GIF", "Send GIFs"), .toggle(.confirmGifs)),
                Row(t("Начало звонка", "Start calls"), .toggle(.confirmCalls)),
                Row(t("Предпросмотр записей", "Preview recordings"), .toggle(.previewRecordings))
            ], header: t("Перед отправкой", "Before sending"),
                footer: t("Обычные голосовые и кружки открываются в предпросмотре после записи. Одноразовые отправляются как обычно.",
                          "Review regular voice and video notes before sending. View-once messages keep their usual behavior."))
            section([
                Row(t("Скрыть похожие каналы", "Hide similar channels"), .toggle(.hideSimilarChannels))
            ], header: t("Каналы", "Channels"))
            section([
                Row(t("Скрывать сообщения заблокированных", "Hide messages from blocked users"), .toggle(.hideBlockedMessages))
            ], header: t("Фильтрация", "Filtering"),
                footer: t("Скрытие сообщений заблокированных действует в группах, включая ветки и темы.",
                          "Hiding messages from blocked users applies to groups, threads, and topics."))
            section([Row(t("Убрать рекламу", "Hide ads"), .toggle(.disableAds))], header: t("Контент", "Content"),
                footer: t("Скрывает рекламу в каналах, поиске и списке чатов.", "Hides sponsored entries in channels, search and the chat list."))
            if FermionMenuPage.hasNotificationService {
                section([Row(t("Быстрые уведомления о сообщениях", "Faster message notifications"), .toggle(.disableNotificationDelay))],
                    header: t("Уведомления", "Notifications"),
                    footer: t("Сокращает ожидание данных для входящего уведомления. На медленном соединении оно может прийти без медиа и звука чата.",
                              "Waits less for incoming message previews. On slow connections, the alert can appear without media or the chat’s custom sound."))
            }
        case .contextMenu:
            section([
                Row(t("Копировать", "Copy"), .toggle(.menuCopy)),
                Row(t("Сохранить медиа", "Save media"), .toggle(.menuSave)),
                Row(t("История правок", "Edit history"), .toggle(.menuEditHistory)),
                Row(t("Снимок сообщения", "Message screenshot"), .toggle(.menuScreenshot)),
                Row(t("Создать фильтр", "Create filter"), .toggle(.menuAddFilter)),
                Row(t("Удалить у себя", "Delete for me"), .toggle(.menuDeleteForMe))
            ], header: t("Действия в меню", "Menu actions"),
                footer: t("Удерживайте строку, чтобы изменить порядок. В чате видны только доступные действия.", "Hold a row to change the order. Only available actions appear in a chat."))
        case .media:
            section([Row(t("Сохранять фото и видео с таймером", "Save timed photos and videos"), .toggle(.saveTtlMedia))],
                footer: t("Добавляет «Сохранить» в меню сообщения с таймером в личном чате.",
                          "Adds Save to the message menu for timed media in direct chats."))
            section([
                Row(t("Ползунок зума", "Camera zoom slider"), .toggle(.showCameraZoomSlider)),
                Row(t("Широкий угол по умолчанию", "Start with ultra-wide camera"), .toggle(.preferUltraWideCamera))
            ], header: t("Камера", "Camera"),
                footer: t("Широкий угол применяется к задней камере Telegram на поддерживаемых iPhone.",
                          "Ultra-wide applies to Telegram’s rear camera on supported iPhones."))
            section([Row(t("Кружки до 60 кадров/с", "Video notes up to 60 fps"), .toggle(.prefer60FpsRoundVideo))],
                header: t("Кружки", "Video notes"),
                footer: t("Использует одну камеру и до 60 кадров/с при поддержке формата.",
                          "Uses a single camera and up to 60 fps when the capture format supports it."))
            section([Row(t("Управление воспроизведением", "Extended playback controls"), .toggle(.extendedPlaybackControls))],
                header: t("Воспроизведение", "Playback"),
                footer: t("Пауза, перемотка и скорость для GIF. Для голосовых и кружков удерживай кнопку скорости, чтобы перемотать на 5 секунд.",
                          "Adds pause, scrubbing, and speed to GIFs. Hold the speed button for five-second skips in voice and video notes."))
        case .history:
            section([
                Row(t("История правок", "Save edit history"), .toggle(.saveEditHistory)),
                Row(t("Удалённые входящие", "Keep deleted incoming messages"), .toggle(.saveDeletedHistory)),
                Row(t("В чате", "In chat"), .marker)
            ], footer: t("Удерживайте сообщение для просмотра правок или аватар чата для просмотра удалённых сообщений. Секретные, защищённые и исчезающие сообщения не сохраняются.", "Hold a message for its edit history or the chat avatar for deleted messages. Secret, protected and disappearing messages are excluded."))
            section([Row(t("Сохранять после исключения", "Keep history after removal"), .toggle(.retainClosedChats))],
                footer: t("Доступная переписка останется на устройстве в закрытых чатах.", "Available messages stay on this device in Closed chats."))
            section([Row(t("Хранилище и архивы", "Storage and archives"), .history)],
                footer: t("Закрытые чаты, срок хранения и перенос истории.", "Closed chats, retention and history transfers."))
        case .tools:
            section([link(.screenshots), Row(t("Фильтры", "Filters"), .filters), Row(t("Экспорт чатов", "Export chats"), .accountExport)])
            if #available(iOS 15.0, *) {
                section([
                    Row(t("Помощник по тексту", "Text assistant"), .toggle(.textAssistant)),
                    Row(t("Настроить сервер", "Configure server"), .textAssistant)
                ], header: t("Выделенный текст", "Selected text"))
            }
            section([Row(t("Локальные плагины", "Local plugins"), .textPlugins)])
        case .integrations:
            section([Row("Lolz", .lolz)])
        case .screenshots:
            section([
                Row(t("Обои чата", "Chat wallpaper"), .toggle(.shotWallpaper)),
                Row(t("Имена в группах", "Names in groups"), .toggle(.shotNames)),
                Row(t("Аватары в группах", "Avatars in groups"), .toggle(.shotAvatars)),
                Row(t("Время и статус", "Time and status"), .toggle(.shotStatus))
            ], header: t("По умолчанию", "Defaults"), footer: t("Для каждого снимка можно изменить эти параметры перед отправкой.", "You can adjust these options for each screenshot before sharing."))
        case .ghost:
            section([Row(page.title(russian: russian), .toggle(.ghostMode))], footer: t("Действует для всех аккаунтов на устройстве.", "Applies to all accounts on this device."))
            section([
                Row(t("Статус «в сети»", "Online status"), .toggle(.ghostDontSendOnline)),
                Row(t("Набор и запись", "Typing and recording"), .toggle(.ghostDontSendTyping)),
                Row(t("Прочтение сообщений", "Read receipts"), .toggle(.ghostDontReadMessages)),
                Row(t("Просмотры историй", "Story views"), .toggle(.ghostDontReadStories))
            ], header: t("Что скрывать", "What to hide"), footer: t("Чаты можно отметить прочитанными вручную. Одноразовые медиа и сообщения с таймером сохраняют отметки воспроизведения. Ответы и реакции на истории видны автору. Сообщения и голосования могут показать вас в сети.", "You can mark chats as read manually. Timed media keep playback receipts. Story authors see replies and reactions. Messages and votes can reveal online status."))
            section([Row(t("Задержка отправки", "Delay sending"), .toggle(.ghostStealthSend))],
                header: t("Отправка", "Sending"),
                footer: t("При скрытом статусе обычный текст в личных чатах отправляется через 15 секунд. До отправки он находится в отложенных сообщениях. Боты, медиа и платные сообщения исключены.", "When hiding your status, direct text messages are scheduled 15 seconds ahead. Bots, media and paid messages are excluded."))
            section([Row(t("Офлайн после отправки", "Go offline after sending"), .toggle(.ghostAutoOffline))],
                header: t("Статус", "Presence"),
                footer: t("Если статус скрыт, после отправки, правки или голосования Fermion повторно запросит офлайн. Telegram может ненадолго показать вас в сети.", "When hiding online status, Fermion requests offline status again after sending, editing or voting. Telegram may briefly show you online."))
            section([Row(t("При ответе или реакции", "On reply or reaction"), .toggle(.ghostReadOnInteract))],
                header: t("Отмечать прочитанным", "Mark as read"),
                footer: t("Если прочтение скрыто, ответ или новая реакция отметят чат прочитанным до выбранного сообщения. Отметка ставится при отправке с устройства, даже без сети. Секретные чаты исключены.", "When receipts are hidden, replying or adding a reaction marks the chat read up to that message when queued, even offline. Secret chats are excluded."))
        case .about:
            section([Row("Fermion", .info, Self.version), Row("Telegram-iOS", .info, "13.0.0")])
            section([project], footer: t("Настройки хранятся на устройстве и применяются ко всем аккаунтам.", "Preferences are stored on this device and apply to all accounts."))
        }
        return groups
    }

    struct Entry {
        let page: FermionMenuPage
        let row: Row
        let keywords: [String]
    }

    static func entries(russian: Bool) -> [Entry] {
        FermionMenuPage.allCases.flatMap { page -> [Entry] in
            let local = groups(page, russian: russian)
            let other = groups(page, russian: !russian)
            return zip(local, other).flatMap { group, translated in
                zip(group.rows, translated.rows).compactMap { row, alternate -> Entry? in
                    if case .info = row.destination { return nil }
                    let terms = [row.title, alternate.title] + row.aliases + [group.header, translated.header].compactMap { $0 }
                    return Entry(page: page, row: row, keywords: terms)
                }
            }
        }
    }

    static func search(_ query: String, entries: [Entry], russian: Bool) -> [Row] {
        func fold(_ string: String) -> String {
            string.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        }
        let words = fold(query).split(whereSeparator: { $0.isWhitespace })
        return entries.compactMap { entry -> Row? in
            let page = entry.page
            let row = entry.row
            if words.isEmpty {
                guard page == .main else { return nil }
            } else {
                let text = fold(entry.keywords.joined(separator: " "))
                guard words.allSatisfy({ text.contains($0) }) else { return nil }
            }
            if case .page = row.destination { return row }
            let path = [page.parent, page].compactMap { $0?.title(russian: russian) }.joined(separator: " › ")
            return Row(row.title, .result(page, row.id), subtitle: path)
        }
    }
}
