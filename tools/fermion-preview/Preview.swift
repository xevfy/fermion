import TelegramCore
import UIKit

/// Simulator-only host. It shares the production menu and stores preferences in its own sandbox.
@main final class FermionPreviewApp: UIResponder, UIApplicationDelegate {
    var window: UIWindow?

    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        let window = UIWindow(frame: UIScreen.main.bounds)
        self.window = window
        let navigation = UINavigationController(rootViewController: PreviewController(page: .main))
        let page = CommandLine.arguments.dropFirst()
            .filter { $0.hasPrefix("--") }
            .compactMap { FermionMenuPage(rawValue: String($0.dropFirst(2))) }
            .first
        if let page, page != .main {
            navigation.pushViewController(PreviewController(page: page), animated: false)
        }
        window.overrideUserInterfaceStyle = CommandLine.arguments.contains("--dark") ? .dark : .light
        window.rootViewController = navigation
        window.makeKeyAndVisible()
        return true
    }
}

private final class PreviewController: UIViewController {
    private let menu: FermionMenuView
    private let headerBlur = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterial))

    init(page: FermionMenuPage, focus: String? = nil) {
        let dark = CommandLine.arguments.contains("--dark")
        let russian = !CommandLine.arguments.contains("--english")
        let color = FermionArtwork.color
        let colors = FermionMenuColors(
            background: color(dark ? 0x000000 : 0xEFEFF4),
            surface: color(dark ? 0x1C1C1D : 0xFFFFFF),
            primary: dark ? .white : .black,
            secondary: color(dark ? 0x98989E : 0x8E8E93),
            separator: dark ? color(0x545458).withAlphaComponent(0.55) : color(0xC8C7CC),
            toggle: color(dark ? 0x67CE67 : 0x35C759),
            dark: dark
        )
        let sample = FermionMenuPreview(page: page, russian: russian, settings: .shared, surface: colors.surface, text: colors.primary,
                                         secondary: colors.secondary, accent: .systemBlue, dark: dark)
        self.menu = FermionMenuView(page: page, russian: russian, colors: colors, settings: .shared, focus: focus, sample: sample)
        super.init(nibName: nil, bundle: nil)
        self.title = page == .main ? "" : page.title(russian: russian)
        if page == .main {
            self.navigationItem.rightBarButtonItem = UIBarButtonItem(image: UIImage(systemName: "magnifyingglass"), primaryAction: UIAction { [weak self] _ in
                self?.navigationController?.pushViewController(PreviewController(page: .search), animated: true)
            })
        }
        self.menu.onCollapse = { [weak self] collapsed in self?.title = collapsed ? "Fermion" : "" }
        self.menu.confirmReset = { [weak self] reset in
            let sheet = UIAlertController(title: russian ? "Сбросить настройки раздела?" : "Reset section settings?", message: nil, preferredStyle: .alert)
            sheet.addAction(UIAlertAction(title: russian ? "Отмена" : "Cancel", style: .cancel))
            sheet.addAction(UIAlertAction(title: russian ? "Сбросить" : "Reset", style: .destructive) { _ in reset() })
            self?.present(sheet, animated: true)
        }
        self.menu.selectMarker = { [weak self] in
            let sheet = UIAlertController(title: russian ? "Удалённые в чате" : "Deleted messages in chat", message: nil, preferredStyle: .alert)
            for (index, label) in FermionMenuCatalog.markers(russian: russian).enumerated() {
                sheet.addAction(UIAlertAction(title: label, style: .default) { _ in FermionSettings.shared.set(.deletedMarkerStyle, index) })
            }
            sheet.addAction(UIAlertAction(title: russian ? "Отмена" : "Cancel", style: .cancel))
            self?.present(sheet, animated: true)
        }
        self.navigationItem.backButtonDisplayMode = .minimal
        self.menu.openPage = { [weak self] page, focus in
            self?.navigationController?.pushViewController(PreviewController(page: page, focus: focus), animated: true)
        }
        self.menu.selectListStyle = { [weak self] in
            guard let self else { return }
            let alert = UIAlertController(title: russian ? "Форма секций" : "Section shape", message: nil, preferredStyle: .alert)
            let titles = russian ? ["Скруглённые", "Компактные", "Прямые"] : ["Rounded", "Compact", "Square"]
            for (index, title) in titles.enumerated() {
                alert.addAction(UIAlertAction(title: title, style: .default, handler: { _ in
                    FermionSettings.shared.set(.fermionListStyle, index)
                }))
            }
            alert.addAction(UIAlertAction(title: russian ? "Отмена" : "Cancel", style: .cancel))
            self.present(alert, animated: true)
        }
        self.menu.selectEmblemFinish = { [weak self] in
            let alert = UIAlertController(title: russian ? "Цвет эмблемы" : "Emblem finish", message: nil, preferredStyle: .alert)
            for finish in FermionEmblemFinish.allCases {
                alert.addAction(UIAlertAction(title: finish.title(russian: russian), style: .default, handler: { _ in
                    FermionSettings.shared.set(.fermionEmblemFinish, finish.rawValue)
                }))
            }
            alert.addAction(UIAlertAction(title: russian ? "Отмена" : "Cancel", style: .cancel))
            self?.present(alert, animated: true)
        }
        self.menu.selectProxyRule = { [weak self] network in
            let alert = UIAlertController(title: network.title(russian: russian), message: nil, preferredStyle: .alert)
            for rule in FermionProxyRule.allCases {
                alert.addAction(UIAlertAction(title: rule.title(russian: russian), style: .default, handler: { _ in
                    FermionSettings.shared.set(network.preference, rule.rawValue)
                }))
            }
            alert.addAction(UIAlertAction(title: russian ? "Отмена" : "Cancel", style: .cancel))
            self?.present(alert, animated: true)
        }
        self.menu.selectCodeFont = { [weak self] in
            guard let self else { return }
            let alert = UIAlertController(title: russian ? "Шрифт кода" : "Code font", message: nil, preferredStyle: .alert)
            for (index, title) in [russian ? "По умолчанию" : "Default", "SF Mono", "Courier New"].enumerated() {
                alert.addAction(UIAlertAction(title: title, style: .default, handler: { _ in
                    FermionSettings.shared.set(.customMonoFont, index)
                }))
            }
            alert.addAction(UIAlertAction(title: russian ? "Отмена" : "Cancel", style: .cancel))
            self.present(alert, animated: true)
        }
        let requiresFermion: (String) -> Void = { [weak self] title in
            guard let self else { return }
            let alert = UIAlertController(title: title,
                message: russian ? "Этот экран доступен в приложении Fermion." : "This screen is available in the Fermion app.",
                preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            self.present(alert, animated: true)
        }
        self.menu.selectAppIcon = { requiresFermion(russian ? "Иконка приложения" : "App icon") }
        self.menu.openProxySubscription = { requiresFermion(russian ? "Прокси-подписка" : "Proxy subscription") }
        self.menu.openFilters = { requiresFermion(russian ? "Фильтры" : "Filters") }
        self.menu.exportAccountChats = { requiresFermion(russian ? "Экспорт чатов" : "Export chats") }
        self.menu.configureTextAssistant = { requiresFermion(russian ? "Текстовый помощник" : "Text assistant") }
        self.menu.configureTextPlugins = { requiresFermion(russian ? "Локальные плагины" : "Local plugins") }
        self.menu.openHistory = { requiresFermion(russian ? "История сообщений" : "Message history") }
        self.menu.openLolz = { requiresFermion("Lolz") }
        self.menu.openProject = {
            if let url = URL(string: "https://github.com/xevfy/fermion") {
                UIApplication.shared.open(url)
            }
        }
        self.menu.updateHeader = { [weak self] in self?.viewIfLoaded?.setNeedsLayout() }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        menu.revealTarget()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        self.view.backgroundColor = self.menu.backgroundColor
        self.view.addSubview(self.menu)
        self.headerBlur.isUserInteractionEnabled = false
        self.view.addSubview(self.headerBlur)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        var insets = self.view.safeAreaInsets
        self.menu.contentInset.bottom = insets.bottom
        insets.bottom = 0
        let blur = FermionSettings.shared.value(.fermionHeaderBlur)
        let oldTop = self.menu.contentInset.top
        let newTop = blur ? insets.top : 0
        if oldTop != newTop {
            let offset = self.menu.contentOffset
            self.menu.contentInset.top = newTop
            self.menu.contentOffset = CGPoint(x: offset.x, y: offset.y + oldTop - newTop)
        }
        self.headerBlur.isHidden = !blur
        self.headerBlur.frame = CGRect(x: 0, y: 0, width: self.view.bounds.width, height: insets.top)
        if blur { insets.top = 0 }
        self.menu.frame = self.view.bounds.inset(by: insets)
    }
}

struct FermionMenuColors {
    let background, surface, primary, secondary, separator, toggle: UIColor
    let dark: Bool
}

// The standalone simulator does not link Telegram's ComponentFlow libraries.
extension FermionMenuView {
    func previewSection(_ rows: [Row], header: String?, footer: String?, settings: FermionSettings) -> (UIView, () -> Void) {
        let group = UIStackView()
        group.axis = .vertical
        group.spacing = 7
        func note(_ text: String, isHeader: Bool = false) {
            let label = UILabel()
            label.font = .preferredFont(forTextStyle: .footnote)
            label.text = text
            label.numberOfLines = 0
            label.textColor = .secondaryLabel
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            if isHeader { label.accessibilityTraits.insert(.header) }
            let container = UIStackView(arrangedSubviews: [label])
            container.layoutMargins = UIEdgeInsets(top: 0, left: 16, bottom: 0, right: 16)
            container.isLayoutMarginsRelativeArrangement = true
            group.addArrangedSubview(container)
        }
        if let header { note(header, isHeader: true) }
        let list = UIStackView()
        list.axis = .vertical
        list.backgroundColor = .secondarySystemGroupedBackground
        list.layer.cornerRadius = 21
        list.layer.cornerCurve = .continuous
        group.addArrangedSubview(list)
        var controls: [(UISwitch, FermionKey<Bool>)] = []
        var separators: [UIView] = []
        var links: [(UITableViewCell, Row)] = []
        for (index, row) in rows.enumerated() {
            if index > 0 {
                let separator = UIView()
                separator.backgroundColor = .separator
                separator.heightAnchor.constraint(equalToConstant: 0.33).isActive = true
                list.addArrangedSubview(separator)
                separators.append(separator)
            }
            let cell = UITableViewCell(style: .value1, reuseIdentifier: nil)
            cell.backgroundColor = .clear
            var content = row.subtitle == nil ? UIListContentConfiguration.valueCell() : .subtitleCell()
            content.text = row.title
            content.secondaryText = row.subtitle ?? (row.value.isEmpty ? nil : row.value)
            content.textProperties.font = .preferredFont(forTextStyle: .body)
            content.secondaryTextProperties.font = .preferredFont(forTextStyle: .footnote)
            content.secondaryTextProperties.color = .secondaryLabel
            let rowHeight = content.textProperties.font.lineHeight + (row.subtitle == nil ? 0 : content.secondaryTextProperties.font.lineHeight + 3) + 24
            cell.heightAnchor.constraint(equalToConstant: max(51, rowHeight)).isActive = true
            switch row.destination {
            case .info: break
            case let .toggle(key):
                let control = UISwitch()
                control.addAction(UIAction { [weak control] _ in settings.set(key, control?.isOn ?? false) }, for: .valueChanged)
                controls.append((control, key))
                cell.accessoryView = control
            default:
                let icon: (String, UIColor)
                switch row.destination {
                case .page(.appearance), .listStyle, .appIcon, .emblemFinish: icon = ("paintbrush.pointed.fill", .systemIndigo)
                case .page(.privacy): icon = ("lock.fill", .systemGray)
                case .page(.connection): icon = ("network", .systemGreen)
                case .page(.history): icon = ("clock.fill", .systemPurple)
                case .page(.tools): icon = ("wrench.and.screwdriver.fill", .systemOrange)
                case .page(.screenshots): icon = ("camera.fill", .systemBlue)
                case .page(.chats), .page(.contextMenu): icon = ("bubble.left.and.bubble.right.fill", .systemGreen)
                case .page(.navigation): icon = ("folder.fill", .systemCyan)
                case .page(.media): icon = ("video.fill", .systemRed)
                case .page(.integrations): icon = ("square.stack.3d.up.fill", .systemPink)
                case .page(.ghost): icon = ("lock.fill", .systemGray)
                case .proxySubscription: icon = ("network", .systemGreen)
                case .filters: icon = ("line.3.horizontal.decrease", .systemPurple)
                case .history: icon = ("clock.arrow.circlepath", .systemPurple)
                case .codeFont: icon = ("chevron.left.forwardslash.chevron.right", .systemBlue)
                case .lolz: icon = ("bubble.left.fill", .systemGreen)
                case .project: icon = ("globe", .systemPurple)
                default: icon = ("info.circle.fill", .systemBlue)
                }
                switch row.destination {
                case .reset: content.textProperties.color = .systemRed
                case .result, .marker: cell.accessoryType = .disclosureIndicator
                default:
                    content.image = UIGraphicsImageRenderer(size: CGSize(width: 30, height: 30)).image { _ in
                        icon.1.setFill()
                        UIBezierPath(roundedRect: CGRect(x: 0, y: 0, width: 30, height: 30), cornerRadius: 8).fill()
                        if let symbol = UIImage(systemName: icon.0, withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .medium)) {
                            let scale = min(1, 21 / max(symbol.size.width, symbol.size.height))
                            let w = symbol.size.width * scale
                            let h = symbol.size.height * scale
                            symbol.withTintColor(.white, renderingMode: .alwaysOriginal).draw(in: CGRect(x: 15 - w/2, y: 15 - h/2, width: w, height: h))
                        }
                    }.withRenderingMode(.alwaysOriginal)
                    cell.accessoryType = .disclosureIndicator
                }
                let button = UIButton(primaryAction: UIAction { [weak self] _ in self?.navigate(row.destination) })
                button.accessibilityLabel = row.title
                button.accessibilityHint = row.subtitle
                button.frame = cell.bounds
                button.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                cell.addSubview(button)
                links.append((cell, row))
            }
            cell.contentConfiguration = content
            list.addArrangedSubview(cell)
            register(cell, row: row)
        }
        if let footer { note(footer) }
        let refresh = { [weak self] in
            guard let self else { return }
            for (control, key) in controls { control.isOn = settings.value(key) }
            for (cell, row) in links where row.subtitle == nil {
                guard var content = cell.contentConfiguration as? UIListContentConfiguration else { continue }
                let detail = self.detail(row)
                content.secondaryText = detail.isEmpty ? nil : detail
                cell.contentConfiguration = content
            }
            switch settings.value(.fermionListStyle) {
            case 1: list.layer.cornerRadius = 11
            case 2: list.layer.cornerRadius = 0
            default: list.layer.cornerRadius = 26
            }
            list.layer.borderWidth = settings.value(.fermionListOutline) ? 0.5 : 0
            list.layer.borderColor = UIColor.separator.resolvedColor(with: self.traitCollection).cgColor
            for separator in separators { separator.isHidden = !settings.value(.fermionListSeparators) }
        }
        refresh()
        return (group, refresh)
    }
}
