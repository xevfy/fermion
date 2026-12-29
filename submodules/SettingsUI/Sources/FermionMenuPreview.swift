import UIKit
import TelegramCore
#if !FERMION_QUICK_PREVIEW
import AccountContext
import TelegramPresentationData
import Display
#endif

/// Only synthetic messages are rendered here, even when the account has history enabled.
final class FermionMenuPreview: UIView {
    typealias Row = FermionMenuCatalog.Row
    private let page: FermionMenuPage
    private let russian: Bool
    private let settings: FermionSettings
    private let surface: UIColor
    private let text: UIColor
    private let secondary: UIColor
    private let accent: UIColor
    private let dark: Bool
    private var rows: [Row] = []
    private var signature: [String] = []
    private var previousWidth: CGFloat = 0
    private var height: CGFloat = 150
    #if !FERMION_QUICK_PREVIEW
    private var context: AccountContext!
    private var data: PresentationData!
    private var node: ThemeSettingsChatPreviewItemNode?

    convenience init?(page: FermionMenuPage, context: AccountContext, data: PresentationData) {
        let list = data.theme.list
        self.init(page: page, russian: data.strings.baseLanguageCode == "ru", settings: .shared,
                  surface: list.itemBlocksBackgroundColor, text: list.itemPrimaryTextColor,
                  secondary: list.itemSecondaryTextColor, accent: list.itemAccentColor, dark: data.theme.overallDarkAppearance)
        self.context = context
        self.data = data
    }
    #endif

    init?(page: FermionMenuPage, russian: Bool, settings: FermionSettings, surface: UIColor, text: UIColor, secondary: UIColor, accent: UIColor, dark: Bool) {
        guard [.history, .appearance, .screenshots, .navigation, .contextMenu].contains(page) else { return nil }
        self.page = page
        self.russian = russian
        self.settings = settings
        self.surface = surface
        self.text = text
        self.secondary = secondary
        self.accent = accent
        self.dark = dark
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        layer.cornerRadius = 24
        layer.cornerCurve = .continuous
        clipsToBounds = true
        backgroundColor = surface
        isAccessibilityElement = true
        accessibilityLabel = tr("Предпросмотр", "Preview")
    }

    required init?(coder: NSCoder) { fatalError() }

    private func tr(_ ru: String, _ en: String) -> String { russian ? ru : en }
    override var intrinsicContentSize: CGSize { CGSize(width: UIView.noIntrinsicMetric, height: height) }

    func update(rows: [Row]) {
        let keys: [FermionKey<Bool>]
        switch page {
        case .appearance: keys = [.wideMessages, .simpleQuotes]
        case .history: keys = [.saveEditHistory, .saveDeletedHistory]
        case .screenshots: keys = [.shotNames, .shotAvatars, .shotWallpaper, .shotStatus]
        case .navigation: keys = [.hideArchive, .hideAllChatsTab, .hideFolderCounters]
        case .contextMenu:
            self.rows = rows.filter { row in
                guard case let .toggle(key) = row.destination else { return false }
                return settings.value(key)
            }
            keys = []
        default: return
        }
        var state = keys.map { settings.value($0) ? "1" : "0" } + self.rows.map { $0.id }
        if page == .history { state.append(String(settings.value(.deletedMarkerStyle))) }
        if page == .appearance { state.append(String(settings.value(.customMonoFont))) }
        guard signature != state else { return }
        signature = state
        if previousWidth > 0 && !UIAccessibility.isReduceMotionEnabled {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.18
            layer.add(fade, forKey: "preview")
        }
        previousWidth = 0
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width >= 120, previousWidth != bounds.width else { return }
        previousWidth = bounds.width
        subviews.forEach { $0.removeFromSuperview() }
        switch page {
        case .navigation: height = folders()
        case .contextMenu: height = actions()
        default: height = chat()
        }
        invalidateIntrinsicContentSize()
    }

    @discardableResult private func label(_ value: String, size: CGFloat, weight: UIFont.Weight = .regular, color: UIColor? = nil) -> UILabel {
        let label = UILabel()
        label.text = value
        label.textColor = color ?? text
        label.font = .systemFont(ofSize: size, weight: weight)
        label.sizeToFit()
        addSubview(label)
        return label
    }

    private func circle(_ value: String, color: UIColor) -> UILabel {
        let badge = label(value, size: 15, weight: .semibold, color: .white)
        badge.textAlignment = .center
        badge.backgroundColor = color
        badge.layer.cornerRadius = 16
        badge.clipsToBounds = true
        return badge
    }

    private func folders() -> CGFloat {
        var tabs = [(tr("Личные", "Personal"), 3), (tr("Каналы", "Channels"), 9)]
        if !settings.value(.hideAllChatsTab) { tabs.insert((tr("Все чаты", "All Chats"), 12), at: 0) }
        let width = bounds.width / CGFloat(tabs.count)
        for (index, tab) in tabs.enumerated() {
            let color = index == 0 ? accent : secondary
            let title = label(tab.0, size: 14, weight: .semibold, color: color)
            let count = settings.value(.hideFolderCounters) ? CGFloat(0) : 26
            let length = min(title.bounds.width, width - count - 6)
            let x = width * (CGFloat(index) + 0.5) - (length + count) / 2
            title.frame = CGRect(x: x, y: 12, width: length, height: 20)
            title.adjustsFontSizeToFitWidth = true
            if count > 0 {
                let badge = label(String(tab.1), size: 11, weight: .bold, color: .white)
                badge.backgroundColor = color
                badge.textAlignment = .center
                badge.layer.cornerRadius = 9
                badge.clipsToBounds = true
                badge.frame = CGRect(x: x + length + 4, y: 13, width: 22, height: 18)
            }
            if index == 0 {
                let line = UIView(frame: CGRect(x: x, y: 39, width: length + count, height: 3))
                line.layer.cornerRadius = 1.5
                line.backgroundColor = accent
                addSubview(line)
            }
        }
        var y: CGFloat = 44
        if !settings.value(.hideArchive) {
            let icon = UIImageView(image: UIImage(systemName: "archivebox.circle.fill"))
            icon.tintColor = secondary
            icon.frame = CGRect(x: 14, y: y + 6, width: 34, height: 34)
            addSubview(icon)
            label(tr("Архив", "Archived Chats"), size: 16, weight: .medium).frame.origin = CGPoint(x: 60, y: y + 13)
            y += 46
        }
        circle(tr("М", "M"), color: .systemIndigo).frame = CGRect(x: 15, y: y + 8, width: 32, height: 32)
        label(tr("Маша", "Mia"), size: 16, weight: .semibold).frame.origin = CGPoint(x: 60, y: y + 4)
        label(tr("Увидимся вечером!", "See you tonight!"), size: 14, color: secondary).frame.origin = CGPoint(x: 60, y: y + 24)
        label("18:20", size: 13, color: secondary).frame.origin = CGPoint(x: bounds.width - 56, y: y + 6)
        return y + 56
    }

    private func actions() -> CGFloat {
        let symbols = ["fermion.menuCopy": "doc.on.doc", "fermion.menuSave": "square.and.arrow.down",
                       "fermion.menuScreenshot": "camera", "fermion.menuEditHistory": "clock.arrow.circlepath",
                       "fermion.menuDeleteForMe": "trash", "fermion.menuAddFilter": "line.3.horizontal.decrease"]
        var y: CGFloat = 6
        if rows.isEmpty {
            label(tr("Нет дополнительных действий", "No extra actions"), size: 15, color: secondary).frame.origin = CGPoint(x: 18, y: 18)
            return 54
        }
        for row in rows {
            let color = row.id == FermionKey<Bool>.menuDeleteForMe.name ? UIColor.systemRed : text
            label(row.title, size: 16, color: color).frame = CGRect(x: 18, y: y, width: bounds.width - 68, height: 36)
            let icon = UIImageView(image: UIImage(systemName: symbols[row.id] ?? "ellipsis"))
            icon.contentMode = .scaleAspectFit
            icon.tintColor = color
            icon.frame = CGRect(x: bounds.width - 39, y: y + 8, width: 20, height: 20)
            addSubview(icon)
            y += 36
        }
        return y + 6
    }

    private func chat() -> CGFloat {
        let shot = page == .screenshots
        let status = !shot || settings.value(.shotStatus)
        let avatar = shot && settings.value(.shotAvatars) ? circle(tr("М", "M"), color: .systemIndigo) : nil
        let names = shot && settings.value(.shotNames)
        let wallpaper = !shot || settings.value(.shotWallpaper)
        let marker = page == .history && settings.value(.saveDeletedHistory) ? settings.value(.deletedMarkerStyle) : 0
        let name = tr("Маша", "Mia")
        let prefix = names ? name + "\n" : ""
        let first = page == .appearance ? tr("Встретимся у входа в парк? Оттуда до набережной всего пять минут.", "Meet at the park entrance? It’s only a five minute walk to the river.") : tr("Увидимся вечером?", "See you tonight?")
        let removed = tr("Я буду к семи", "I’ll be there by seven")
        let edited = page == .history && settings.value(.saveEditHistory)
        let answer = page == .appearance ? tr("Да, в 19:00", "Yes, at 19:00") : tr("Да, до встречи!", "See you there!")
        let quote = page == .appearance ? (name, tr("Какой у нас план?", "What’s the plan?")) : nil

        #if !FERMION_QUICK_PREVIEW
        var incoming = ChatPreviewMessageItem(outgoing: false, reply: quote, text: prefix + first, nameColor: .preset(.blue), backgroundEmojiId: nil)
        if names { incoming.entities = [MessageTextEntity(range: 0 ..< name.utf16.count, type: .Bold)] }
        var messages = [incoming]
        if marker > 0 { messages.append(ChatPreviewMessageItem(outgoing: false, reply: nil, text: removed, nameColor: .preset(.blue), backgroundEmojiId: nil)) }
        var outgoing = ChatPreviewMessageItem(outgoing: true, reply: nil, text: answer, nameColor: .preset(.blue), backgroundEmojiId: nil)
        if page == .appearance { outgoing.entities = [MessageTextEntity(range: (answer.utf16.count - 5) ..< answer.utf16.count, type: .Code)] }
        if edited { outgoing.edited = true }
        messages.append(outgoing)
        let item = ThemeSettingsChatPreviewItem(context: context, systemStyle: .glass, theme: data.theme, componentTheme: data.theme,
            strings: data.strings, sectionId: 0, fontSize: data.chatFontSize, chatBubbleCorners: data.chatBubbleCorners,
            wallpaper: wallpaper ? data.chatWallpaper : .color(dark ? 0x18212B : 0xE2E9F0), dateTimeFormat: data.dateTimeFormat,
            nameDisplayOrder: data.nameDisplayOrder, messageItems: messages)
        let node = ThemeSettingsChatPreviewItemNode()
        self.node = node
        addSubview(node.view)
        return node.renderFermionSample(item, width: bounds.width, showStatus: status, deletedStyle: marker, avatar: avatar)
        #else
        // The small simulator host doesn't link Telegram's chat renderer.
        backgroundColor = wallpaper ? FermionArtwork.color(dark ? 0x1B2A38 : 0xC5DFD1) : FermionArtwork.color(dark ? 0x18212B : 0xE2E9F0)
        var y: CGFloat = 12
        func bubble(_ value: String, outgoing: Bool = false, faded: Bool = false) {
            let message = label(value, size: 16)
            message.numberOfLines = 0
            let width = bounds.width * (settings.value(.wideMessages) ? 0.90 : 0.75) - 24
            let size = message.sizeThatFits(CGSize(width: width, height: 500))
            let showTime = status && (!faded || marker == 2)
            let w = min(width, max(80, size.width + (showTime ? 46 : 0))) + 24
            let x = outgoing ? bounds.width - w - 10 : avatar == nil ? 10 : 48
            let h = size.height + 16 + (showTime && size.width + 46 > width ? 12 : 0)
            let bg = UIView(frame: CGRect(x: x, y: y, width: w, height: h))
            bg.backgroundColor = outgoing ? FermionArtwork.color(dark ? 0x365782 : 0xDCF8C6) : surface
            bg.layer.cornerRadius = 16
            addSubview(bg)
            bg.addSubview(message)
            message.frame = CGRect(x: 12, y: 7, width: w - 24, height: size.height)
            if showTime {
                let stamp = label((outgoing && edited ? tr("изм. ", "edited ") : "") + "18:20", size: 11, color: secondary)
                bg.addSubview(stamp)
                stamp.frame.origin = CGPoint(x: w - stamp.bounds.width - 9, y: h - 19)
            }
            if faded { bg.alpha = 0.64 }
            y += h + 5
        }
        let reply = quote.map { (settings.value(.simpleQuotes) ? "│ " : "❝ ") + $0.1 + "\n" } ?? ""
        bubble(prefix + reply + first)
        avatar?.frame = CGRect(x: 9, y: y - 37, width: 32, height: 32)
        if marker > 0 { bubble(removed, faded: true) }
        bubble(answer, outgoing: true)
        return y + 7
        #endif
    }
}
