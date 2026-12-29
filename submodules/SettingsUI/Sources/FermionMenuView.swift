import SwiftSignalKit
import TelegramCore
import UIKit

#if !FERMION_QUICK_PREVIEW
import TelegramPresentationData
import ComponentFlow
import ListSectionComponent
import ListActionItemComponent
import MultilineTextComponent
#endif

final class FermionMenuView: UIScrollView, UISearchBarDelegate, UIContextMenuInteractionDelegate {
    typealias Row = FermionMenuCatalog.Row
    typealias Destination = FermionMenuCatalog.Destination
    typealias Group = FermionMenuCatalog.Group
    private let page: FermionMenuPage
    private let focus: String?
    private let groups: [Group]
    private lazy var entries = FermionMenuCatalog.entries(russian: russian)
    private let sections = UIStackView()
    private var rendered: [[String]]?
    private var rowViews: [String: UIView] = [:]
    private var searchBar: UISearchBar?
    private var sample: FermionMenuPreview?
    private weak var brand: UIView?
    private var collapsed = false
    var onCollapse: ((Bool) -> Void)?
    var confirmReset: ((@escaping () -> Void) -> Void)?
    var selectMarker: (() -> Void)?
    var historySize = "" { didSet { refreshers.forEach { $0() } } }
    var proxyStatus = "" { didSet { refreshers.forEach { $0() } } }
    var filterCount = 0 { didSet { refreshers.forEach { $0() } } }

    private let settings: FermionSettings
    let russian: Bool
    var openPage: ((FermionMenuPage, String?) -> Void)?
    var openLolz: (() -> Void)?
    var openHistory: (() -> Void)?
    var exportAccountChats: (() -> Void)?
    var configureTextAssistant: (() -> Void)?
    var configureTextPlugins: (() -> Void)?
    var openProxySubscription: (() -> Void)?
    var selectProxyRule: ((FermionProxyRuleNetwork) -> Void)?
    var openFilters: (() -> Void)?
    var selectAppIcon: (() -> Void)?
    var selectCodeFont: (() -> Void)?
    var selectListStyle: (() -> Void)?
    var selectEmblemFinish: (() -> Void)?
    var updateHeader: (() -> Void)?
    var openProject: (() -> Void)?
    private var observer: Disposable?
    private let stack = UIStackView()
    private weak var emblem: FermionEmblemView?
    private var didAnimateSections = false

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, !didAnimateSections else { return }
        didAnimateSections = true
        guard settings.value(.fermionCascade), !UIAccessibility.isReduceMotionEnabled else { return }
        for (index, section) in sections.arrangedSubviews.prefix(7).enumerated() {
            section.alpha = 0.3
            section.transform = CGAffineTransform(translationX: 0, y: 8)
            UIView.animate(withDuration: 0.22, delay: Double(index) * 0.035, options: [.allowUserInteraction, .curveEaseOut]) {
                section.alpha = 1
                section.transform = .identity
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if let emblem, let brand {
            let scroll = max(0, contentOffset.y + adjustedContentInset.top)
            let progress = min(1, scroll / max(1, brand.bounds.height - 30))
            let scale = UIAccessibility.isReduceMotionEnabled ? 1 : 1 - 0.26 * progress
            brand.transform = CGAffineTransform(scaleX: scale, y: scale)
            brand.alpha = 1 - max(0, progress - 0.55) / 0.45
            if collapsed != (progress > 0.83) {
                collapsed = progress > 0.83
                onCollapse?(collapsed)
            }
            emblem.isInViewport = bounds.intersects(emblem.convert(emblem.bounds, to: self))
        }
    }
    private var refreshers: [() -> Void] = []

    #if !FERMION_QUICK_PREVIEW
    typealias Palette = PresentationTheme
    #else
    typealias Palette = FermionMenuColors
    #endif
    private let colors: Palette
    init(page: FermionMenuPage, russian: Bool, colors: Palette, settings: FermionSettings, focus: String? = nil, sample: FermionMenuPreview? = nil) {
        self.page = page
        self.focus = focus
        self.groups = FermionMenuCatalog.groups(page, russian: russian)
        self.sample = sample
        self.colors = colors
        self.settings = settings
        self.russian = russian
        super.init(frame: .zero)
        #if !FERMION_QUICK_PREVIEW
        self.backgroundColor = colors.list.blocksBackgroundColor
        self.overrideUserInterfaceStyle = colors.overallDarkAppearance ? .dark : .light
        #else
        self.backgroundColor = colors.background
        #endif
        self.alwaysBounceVertical = true
        self.showsHorizontalScrollIndicator = false
        self.contentInsetAdjustmentBehavior = .never
        stack.axis = .vertical
        stack.spacing = 22
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        let width = stack.widthAnchor.constraint(equalTo: frameLayoutGuide.widthAnchor, constant: -32)
        width.priority = .defaultHigh
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: contentLayoutGuide.topAnchor, constant: 12),
            stack.centerXAnchor.constraint(equalTo: frameLayoutGuide.centerXAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualTo: frameLayoutGuide.widthAnchor, constant: -32),
            stack.widthAnchor.constraint(lessThanOrEqualToConstant: 540), width,
            contentLayoutGuide.widthAnchor.constraint(equalTo: frameLayoutGuide.widthAnchor),
            contentLayoutGuide.bottomAnchor.constraint(equalTo: stack.bottomAnchor, constant: 28)
        ])
        sections.axis = .vertical
        sections.spacing = 22
        if page == .main {
            let logo = FermionEmblemView()
            let title = UILabel()
            title.text = "Fermion"
            title.font = UIFontMetrics(forTextStyle: .title1).scaledFont(for: .systemFont(ofSize: 28, weight: .bold))
            let version = UILabel()
            version.font = .preferredFont(forTextStyle: .subheadline)
            version.text = FermionMenuCatalog.version
            #if FERMION_QUICK_PREVIEW
            title.textColor = colors.primary
            version.textColor = colors.secondary
            #else
            title.textColor = colors.list.itemPrimaryTextColor
            version.textColor = colors.list.freeTextColor
            #endif
            title.textAlignment = .center
            version.textAlignment = .center
            let brand = UIStackView(arrangedSubviews: [logo, title, version])
            brand.axis = .vertical
            brand.setCustomSpacing(3, after: title)
            stack.addArrangedSubview(brand)
            self.emblem = logo
            self.brand = brand
        } else if page == .search {
            let field = UISearchBar()
            field.searchBarStyle = .minimal
            field.placeholder = russian ? "Поиск по настройкам Fermion" : "Search Fermion settings"
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
            field.delegate = self
            stack.addArrangedSubview(field)
            stack.setCustomSpacing(8, after: field)
            keyboardDismissMode = .interactive
            searchBar = field
        }
        if let sample { stack.addArrangedSubview(sample) }
        stack.addArrangedSubview(sections)
        refresh()
        observer = (settings.changes |> deliverOnMainQueue).start(next: { [weak self] in self?.refresh() })
    }

    private func tr(_ ru: String, _ en: String) -> String { russian ? ru : en }

    var query: String {
        get { searchBar?.text ?? "" }
        set { searchBar?.text = newValue; refresh() }
    }

    func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
        setContentOffset(CGPoint(x: 0, y: -adjustedContentInset.top), animated: false)
        refresh()
    }

    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
        searchBar.resignFirstResponder()
    }

    private var didReveal = false
    func revealTarget() {
        guard !didReveal else { return }
        didReveal = true
        searchBar?.becomeFirstResponder()
        guard let focus else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.layoutIfNeeded()
            guard let view = self.rowViews[focus] else { return }
            let rect = view.convert(view.bounds, to: self)
            self.scrollRectToVisible(rect.insetBy(dx: 0, dy: -34), animated: false)
            let highlight = UIView(frame: view.bounds)
            highlight.isUserInteractionEnabled = false
            highlight.backgroundColor = self.tintColor.withAlphaComponent(0.2)
            highlight.layer.cornerRadius = 12
            view.addSubview(highlight)
            UIView.animate(withDuration: 0.65, delay: 0.5, options: [.allowUserInteraction], animations: {
                highlight.alpha = 0
            }, completion: { _ in highlight.removeFromSuperview() })
        }
    }

    private var switches: [FermionKey<Bool>] {
        groups.flatMap { $0.rows }.compactMap { if case let .toggle(key) = $0.destination { return key }; return nil }
    }
    private var choices: [FermionKey<Int>] { groups.flatMap { $0.rows }.compactMap { $0.choice } }

    private func visibleGroups() -> [Group] {
        if page == .search {
            let rows = FermionMenuCatalog.search(query, entries: entries, russian: russian)
            return rows.isEmpty ? [Group([Row(tr("Ничего не найдено", "No results"), .info)])] : [Group(rows)]
        }
        var result: [Group] = []
        if page == .main {
            let favorites = settings.value(.favoriteSettings).compactMap { id in
                entries.first(where: { $0.page != .main && $0.row.id == id })?.row
            }
            if !favorites.isEmpty { result.append(Group(favorites, header: tr("Избранное", "Favorites"))) }
        }
        for group in groups {
            var rows = group.rows.filter { row in
                guard let parent = row.parentSwitch else { return true }
                return row.id == focus || settings.value(parent)
            }
            guard !rows.isEmpty else { continue }
            if page == .contextMenu {
                let order = settings.messageActionOrder
                rows = order.compactMap { id in group.rows.first { $0.id == id } }
            }
            result.append(Group(rows, header: group.header, footer: group.footer))
        }
        if !switches.isEmpty || !choices.isEmpty {
            result.append(Group([Row(tr("Сбросить настройки раздела", "Reset section settings"), .reset)]))
        }
        return result
    }

    private func refresh() {
        emblem?.animationEnabled = settings.value(.animateFermionEmblem)
        emblem?.finish = FermionEmblemFinish(rawValue: settings.value(.fermionEmblemFinish)) ?? .blue
        let visible = visibleGroups()
        sample?.update(rows: visible.first?.rows ?? [])
        let ids = visible.map { $0.rows.map { $0.id } }
        if ids != rendered {
            let animate = rendered != nil && window != nil && page != .search && !UIAccessibility.isReduceMotionEnabled
            if animate {
                let fade = CATransition()
                fade.duration = 0.22
                fade.type = .fade
                sections.layer.add(fade, forKey: "settings")
            }
            rendered = ids
            refreshers.removeAll()
            rowViews.removeAll()
            sections.arrangedSubviews.forEach { $0.removeFromSuperview() }
            for group in visible { section(group.rows, header: group.header, footer: group.footer) }
        }
        refreshers.forEach { $0() }
        updateHeader?()
    }

    func detail(_ row: Row) -> String {
        func choice(_ names: [String], _ key: FermionKey<Int>) -> String {
            let index = settings.value(key)
            return names.indices.contains(index) ? names[index] : names[0]
        }
        switch row.destination {
        case .page(.ghost): return settings.value(.ghostMode) ? tr("Вкл.", "On") : tr("Выкл.", "Off")
        case .page(.history), .history: return historySize
        case .page(.connection), .proxySubscription: return proxyStatus
        case .filters: return filterCount == 0 ? "" : String(filterCount)
        case .marker: return choice(FermionMenuCatalog.markers(russian: russian), .deletedMarkerStyle)
        case .listStyle: return choice(russian ? ["Скруглённые", "Компактные", "Прямые"] : ["Rounded", "Compact", "Square"], .fermionListStyle)
        case .codeFont: return choice([tr("Стандартный", "Default"), "SF Mono", "Courier New"], .customMonoFont)
        case let .proxyRule(network): return (FermionProxyRule(rawValue: settings.value(network.preference)) ?? .keep).title(russian: russian)
        case .emblemFinish: return (FermionEmblemFinish(rawValue: settings.value(.fermionEmblemFinish)) ?? .blue).title(russian: russian)
        default: return row.value
        }
    }

    func register(_ view: UIView, row: Row) {
        guard rowViews[row.id] !== view else { return }
        rowViews[row.id] = view
        view.accessibilityIdentifier = "fermion.row." + row.id
        switch row.destination {
        case .info, .reset: return
        case .page(let target) where target.parent == nil: return
        default: break
        }
        view.addInteraction(UIContextMenuInteraction(delegate: self))
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard let id = rowViews.first(where: { $0.value === interaction.view })?.key else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            guard let self else { return nil }
            let favorites = self.settings.value(.favoriteSettings)
            let pinned = favorites.contains(id)
            var actions: [UIMenuElement] = [
                UIAction(title: pinned ? self.tr("Убрать из избранного", "Remove from favorites") : self.tr("В избранное", "Add to favorites"),
                         image: UIImage(systemName: pinned ? "star.slash" : "star")) { [weak self] _ in
                    guard let self else { return }
                    var ids = self.settings.value(.favoriteSettings).filter { $0 != id }
                    if !pinned { ids.append(id) }
                    self.settings.set(.favoriteSettings, ids)
                    UISelectionFeedbackGenerator().selectionChanged()
                }
            ]
            if self.page == .contextMenu || self.page == .main {
                let isMenu = self.page == .contextMenu
                let order = isMenu ? self.settings.messageActionOrder : favorites
                if let index = order.firstIndex(of: id) {
                    for delta in [-1, 1] where order.indices.contains(index + delta) {
                        let label = delta < 0 ? self.tr("Выше", "Move up") : self.tr("Ниже", "Move down")
                        actions.append(UIAction(title: label, image: UIImage(systemName: delta < 0 ? "arrow.up" : "arrow.down")) { [weak self] _ in
                            var updated = order
                            updated.swapAt(index, index + delta)
                            self?.settings.set(isMenu ? .menuOrder : .favoriteSettings, updated)
                            UISelectionFeedbackGenerator().selectionChanged()
                        })
                    }
                }
            }
            return UIMenu(children: actions)
        }
    }

    required init?(coder: NSCoder) { fatalError() }
    deinit { observer?.dispose() }

    func navigate(_ destination: Destination) {
        switch destination {
        case let .page(page): openPage?(page, nil)
        case let .result(page, id): openPage?(page, id)
        case .marker: selectMarker?()
        case .reset:
            confirmReset? { [weak self] in
                guard let self else { return }
                self.settings.reset(switches: self.switches, choices: self.choices, menuOrder: self.page == .contextMenu)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            }
        case .filters: openFilters?()
        case .history: openHistory?()
        case .accountExport: exportAccountChats?()
        case .textAssistant: configureTextAssistant?()
        case .textPlugins: configureTextPlugins?()
        case .proxySubscription: openProxySubscription?()
        case let .proxyRule(network): selectProxyRule?(network)
        case .codeFont: selectCodeFont?()
        case .listStyle: selectListStyle?()
        case .emblemFinish: selectEmblemFinish?()
        case .appIcon: selectAppIcon?()
        case .lolz: openLolz?()
        case .project: openProject?()
        default: break
        }
    }

    #if !FERMION_QUICK_PREVIEW
    private static let lolzSettingsIcon: UIImage? = {
        guard let logo = UIImage(named: "FermionLolz/Logo") else { return nil }
        let size = CGSize(width: 30, height: 30)
        return UIGraphicsImageRenderer(size: size).image { _ in
            let bounds = CGRect(origin: .zero, size: size)
            UIBezierPath(roundedRect: bounds, cornerRadius: 8).addClip()
            logo.draw(in: bounds)
        }.withRenderingMode(.alwaysOriginal)
    }()

    private func section(_ rows: [Row], header: String? = nil, footer: String? = nil) {
        let host = FermionSection()
        let theme = colors
        host.didLayout = { [weak self] view in
            for row in rows {
                if let cell = view.itemView(id: row.id) { self?.register(cell, row: row) }
            }
        }
        host.make = { [weak self] in
            guard let self else { return nil }
            func text(_ string: String, _ style: UIFont.TextStyle = .footnote, _ color: UIColor? = nil) -> AnyComponent<Empty> {
                AnyComponent(MultilineTextComponent(text: .plain(NSAttributedString(string: string, attributes: [.font: UIFont.preferredFont(forTextStyle: style), .foregroundColor: color ?? theme.list.freeTextColor])), maximumNumberOfLines: 0))
            }
            let items = rows.enumerated().map { index, row -> AnyComponentWithIdentity<Empty> in
                var image: UIImage?
                var accessory: ListActionItemComponent.Accessory? = .arrow
                var action: ((UIView) -> Void)? = { [weak self] _ in self?.navigate(row.destination) }
                switch row.destination {
                case .page(.privacy): image = PresentationResourcesSettings.security
                case .page(.history): image = PresentationResourcesSettings.clock
                case .page(.connection): image = PresentationResourcesSettings.proxy
                case .page(.tools): image = PresentationResourcesSettings.settings
                case .page(.integrations): image = PresentationResourcesSettings.business
                case .page(.screenshots): image = PresentationResourcesSettings.photos
                case .reset: accessory = nil
                case .marker, .result: break
                case .page(.appearance), .listStyle, .appIcon, .emblemFinish: image = PresentationResourcesSettings.appearance
                case .page(.navigation): image = PresentationResourcesSettings.chatFolders
                case .page(.chats), .page(.contextMenu): image = PresentationResourcesSettings.chatHistory
                case .page(.media): image = PresentationResourcesSettings.videos
                case .page(.ghost): image = PresentationResourcesSettings.security
                case .page, .codeFont, .textAssistant, .textPlugins: image = PresentationResourcesSettings.faq
                case .filters: image = PresentationResourcesSettings.dataUsage
                case .proxySubscription, .proxyRule: image = PresentationResourcesSettings.proxy
                case .history: image = PresentationResourcesSettings.timer
                case .accountExport: image = PresentationResourcesSettings.files
                case .lolz: image = Self.lolzSettingsIcon
                case .project: image = PresentationResourcesSettings.language
                case .info:
                    action = nil
                    accessory = nil
                case let .toggle(key):
                    action = nil
                    accessory = .toggle(.init(style: .regular, isOn: self.settings.value(key), action: { [weak self] value in
                        self?.settings.set(key, value)
                    }))
                }
                let left: ListActionItemComponent.LeftIcon? = image.map { .custom(AnyComponentWithIdentity(id: index, component: AnyComponent(ComponentFlow.Image(image: $0, contentMode: .center))), false) }
                let value = self.detail(row)
                let detail: ListActionItemComponent.Icon? = value.isEmpty ? nil : .init(component: AnyComponentWithIdentity(id: index, component: text(value, .body, theme.list.itemSecondaryTextColor)))
                let title: AnyComponent<Empty>
                if case .reset = row.destination {
                    title = text(row.title, .body, theme.list.itemDestructiveColor)
                } else if let subtitle = row.subtitle {
                    let attributedTitle = NSMutableAttributedString(string: row.title, attributes: [
                        .font: UIFont.preferredFont(forTextStyle: .body), .foregroundColor: theme.list.itemPrimaryTextColor
                    ])
                    attributedTitle.append(NSAttributedString(string: "\n" + subtitle, attributes: [
                        .font: UIFont.preferredFont(forTextStyle: .footnote), .foregroundColor: theme.list.itemSecondaryTextColor
                    ]))
                    title = AnyComponent(MultilineTextComponent(text: .plain(attributedTitle), maximumNumberOfLines: 0, lineSpacing: 0.1))
                } else {
                    title = text(row.title, .body, theme.list.itemPrimaryTextColor)
                }
                return AnyComponentWithIdentity(id: row.id, component: AnyComponent(ListActionItemComponent(theme: theme, style: .glass,
                    title: title, verticalAlignment: .middle, leftIcon: left, icon: detail, accessory: accessory, action: action)))
            }
            let style: ListSectionComponent.Style
            switch self.settings.value(.fermionListStyle) {
            case 1: style = .legacy
            case 2: style = .plain
            default: style = .glass
            }
            return ListSectionComponent(theme: theme, style: style, header: header.map { text($0) }, footer: footer.map { text($0) },
                items: items, displaySeparators: self.settings.value(.fermionListSeparators))
        }
        refreshers.append { [weak host, weak self] in
            guard let host, let self else { return }
            host.outline = self.settings.value(.fermionListOutline) ? theme.list.itemBlocksSeparatorColor : nil
            host.setNeedsLayout()
        }
        sections.addArrangedSubview(host)
    }
    #else
    private func section(_ rows: [Row], header: String? = nil, footer: String? = nil) {
        let preview = previewSection(rows, header: header, footer: footer, settings: settings)
        sections.addArrangedSubview(preview.0)
        refreshers.append(preview.1)
    }
    #endif
}

#if !FERMION_QUICK_PREVIEW
private final class FermionSection: UIView {
    var didLayout: ((ListSectionComponent.View) -> Void)?
    var make: (() -> ListSectionComponent?)?
    var outline: UIColor?
    private let component = ComponentView<Empty>()
    private var height: CGFloat = 1
    override var intrinsicContentSize: CGSize { CGSize(width: UIView.noIntrinsicMetric, height: height) }
    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, let model = make?() else { return }
        let size = component.update(transition: .immediate, component: AnyComponent(model), environment: {}, containerSize: CGSize(width: bounds.width, height: 10000))
        if let view = component.view {
            if view.superview == nil { addSubview(view) }
            view.frame = CGRect(origin: .zero, size: size)
            if let list = view as? ListSectionComponent.View { didLayout?(list) }
            if let body = (view as? ListSectionComponent.View)?.contentViewImpl {
                let radius: CGFloat
                switch model.style {
                case .glass: radius = 26
                case .legacy: radius = 11
                case .plain: radius = 0
                }
                body.layer.cornerRadius = radius
                body.layer.cornerCurve = .continuous
                body.layer.borderColor = outline?.cgColor
                body.layer.borderWidth = outline == nil ? 0 : 1 / (window?.screen.scale ?? 2)
            }
        }
        if height != size.height {
            height = size.height
            invalidateIntrinsicContentSize()
        }
    }
}
#endif
