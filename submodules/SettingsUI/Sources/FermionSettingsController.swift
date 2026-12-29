import AccountContext
import AlertUI
import AsyncDisplayKit
import ChatListUI
import Display
import PresentationDataUtils
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import UIKit

public func fermionSettingsController(context: AccountContext) -> ViewController {
    return FermionSettingsController(context: context, page: .main)
}

final class FermionSettingsController: ViewController {
    private let context: AccountContext
    private let page: FermionMenuPage
    private let focus: String?
    private let statusSubscriptions = DisposableSet()
    private var data: PresentationData
    private var menu: FermionMenuView?
    private var presentationDisposable: Disposable?
    private let headerBlur = UIVisualEffectView()
    private var headerBlurStyle: UIBlurEffect.Style?

    init(context: AccountContext, page: FermionMenuPage, focus: String? = nil) {
        self.context = context
        self.page = page
        self.focus = focus
        self.data = context.sharedContext.currentPresentationData.with { $0 }
        super.init(navigationBarPresentationData: NavigationBarPresentationData(presentationData: self.data, style: .glass))
        self._hasGlassStyle = true
        self.updateTitle()
        self.scrollToTop = { [weak self] in
            guard let menu = self?.menu else { return }
            menu.setContentOffset(CGPoint(x: 0, y: -menu.adjustedContentInset.top), animated: true)
        }
        self.presentationDisposable = (context.sharedContext.presentationData
        |> deliverOnMainQueue).start(next: { [weak self] data in
            guard let self, self.data.theme !== data.theme || self.data.strings !== data.strings || self.data.chatWallpaper != data.chatWallpaper || self.data.chatFontSize != data.chatFontSize || self.data.chatBubbleCorners != data.chatBubbleCorners else {
                return
            }
            self.data = data
            self.updateTitle()
            self.navigationBar?.updatePresentationData(NavigationBarPresentationData(presentationData: data, style: .glass), transition: .immediate)
            if self.isNodeLoaded {
                self.installMenu()
                self.requestLayout(transition: .immediate)
            }
        })
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        self.presentationDisposable?.dispose()
        self.statusSubscriptions.dispose()
    }

    private func updateTitle() {
        self.title = self.page == .main ? "" : self.page.title(russian: self.data.strings.baseLanguageCode == "ru")
        if self.page == .main {
            let item = UIBarButtonItem(image: UIImage(systemName: "magnifyingglass"), style: .plain, target: self, action: #selector(search))
            item.accessibilityLabel = self.data.strings.baseLanguageCode == "ru" ? "Поиск" : "Search"
            self.navigationItem.rightBarButtonItem = item
        }
        self.statusBar.statusBarStyle = self.data.theme.rootController.statusBarStyle.style
        self.navigationItem.backBarButtonItem = UIBarButtonItem(title: self.data.strings.Common_Back, style: .plain, target: nil, action: nil)
    }

    @objc private func search() {
        self.push(FermionSettingsController(context: context, page: .search))
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        self.menu?.revealTarget()
    }

    override func loadDisplayNode() {
        self.displayNode = ASDisplayNode()
        self.headerBlur.isUserInteractionEnabled = false
        self.headerBlur.accessibilityElementsHidden = true
        self.displayNode.view.insertSubview(self.headerBlur, at: 0)
        self.installMenu()
        self.observeStatus()
        self.displayNodeDidLoad()
    }

    private func observeStatus() {
        // Keep account-specific observations scoped to the screens showing them.
        if page == .main || page == .history {
            statusSubscriptions.add((FermionHistoryStore.shared.counts(account: context.account.peerId)
            |> deliverOnMainQueue).start(next: { [weak self] counts in
                let bytes = counts?.contentBytes ?? 0
                self?.menu?.historySize = bytes == 0 ? "" : ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
            }))
        }
        if page == .main || page == .tools {
            statusSubscriptions.add((FermionFilterEngine.shared.changes |> deliverOnMainQueue).start(next: { [weak self] _ in
                self?.menu?.filterCount = FermionFilterEngine.shared.rules.filter { $0.enabled && $0.isValid }.count
            }))
        }
        if page == .main || page == .connection {
            statusSubscriptions.add((context.sharedContext.accountManager.sharedData(keys: [SharedDataKeys.proxySettings, FermionProxyListMetadata.key])
            |> deliverOnMainQueue).start(next: { [weak self] values in
                guard let self else { return }
                guard let server = values.entries[SharedDataKeys.proxySettings]?.get(ProxySettings.self)?.effectiveActiveServer else {
                    self.menu?.proxyStatus = ""
                    return
                }
                let metadata = values.entries[FermionProxyListMetadata.key]?.get(FermionProxyListMetadata.self)
                let label = metadata?[server].name ?? ""
                let managed = FermionSubscriptionTunnel.isManaged(server)
                let fallback = managed ? (self.data.strings.baseLanguageCode == "ru" ? "Подписка" : "Subscription") : server.host
                let title = label.isEmpty ? fallback : label
                self.menu?.proxyStatus = title.count > 16 ? String(title.prefix(15)) + "…" : title
            }))
        }
    }

    private func installMenu() {
        let previous = self.menu
        self.menu?.removeFromSuperview()
        let list = self.data.theme.list
        self.displayNode.backgroundColor = list.blocksBackgroundColor
        let menu = FermionMenuView(page: self.page, russian: self.data.strings.baseLanguageCode == "ru", colors: self.data.theme, settings: .shared,
            focus: focus, sample: FermionMenuPreview(page: page, context: context, data: data))
        if let previous {
            menu.historySize = previous.historySize
            menu.filterCount = previous.filterCount
            menu.proxyStatus = previous.proxyStatus
            menu.query = previous.query
            menu.contentOffset.y = previous.contentOffset.y + previous.contentInset.top
        }
        menu.onCollapse = { [weak self] collapsed in self?.title = collapsed ? "Fermion" : "" }
        menu.selectMarker = { [weak self] in
            guard let self else { return }
            let russian = self.data.strings.baseLanguageCode == "ru"
            let current = FermionSettings.shared.value(.deletedMarkerStyle)
            let actions = FermionMenuCatalog.markers(russian: russian).enumerated().map { index, name in
                TextAlertAction(type: .genericAction, title: current == index ? "✓ " + name : name, action: {
                    FermionSettings.shared.set(.deletedMarkerStyle, index)
                })
            } + [TextAlertAction(type: .defaultAction, title: self.data.strings.Common_Cancel, action: {})]
            self.present(textAlertController(context: self.context, title: russian ? "Удалённые в чате" : "Deleted messages in chat",
                text: "", actions: actions, actionLayout: .vertical), in: .window(.root))
        }
        menu.confirmReset = { [weak self] reset in
            guard let self else { return }
            let russian = self.data.strings.baseLanguageCode == "ru"
            self.present(textAlertController(context: self.context, title: russian ? "Сбросить настройки раздела?" : "Reset section settings?",
                text: russian ? "Сбросятся переключатели и параметры на этой странице. Данные и избранное сохранятся." : "Only switches and options on this page will reset. Data and favorites will be kept.",
                actions: [
                    TextAlertAction(type: .defaultAction, title: self.data.strings.Common_Cancel, action: {}),
                    TextAlertAction(type: .destructiveAction, title: russian ? "Сбросить" : "Reset", action: reset)
                ]), in: .window(.root))
        }
        menu.updateHeader = { [weak self] in
            guard let self, self.headerBlur.isHidden == FermionSettings.shared.value(.fermionHeaderBlur) else { return }
            self.requestLayout(transition: .immediate)
        }
        menu.openPage = { [weak self] page, focus in
            guard let self else { return }
            self.push(FermionSettingsController(context: self.context, page: page, focus: focus))
        }
        menu.openProxySubscription = { [weak self] in
            guard let self else { return }
            self.push(fermionProxySubscriptionController(context: self.context))
        }
        menu.selectProxyRule = { [weak self] network in
            guard let self else { return }
            let russian = self.data.strings.baseLanguageCode == "ru"
            let current = FermionSettings.shared.value(network.preference)
            let actions = FermionProxyRule.allCases.map { rule in
                let title = rule.title(russian: russian)
                return TextAlertAction(type: .genericAction, title: current == rule.rawValue ? "✓ " + title : title, action: {
                    FermionSettings.shared.set(network.preference, rule.rawValue)
                })
            } + [TextAlertAction(type: .defaultAction, title: self.data.strings.Common_Cancel, action: {})]
            self.present(textAlertController(context: self.context, title: network.title(russian: russian), text: "",
                actions: actions, actionLayout: .vertical), in: .window(.root))
        }
        menu.openFilters = { [weak self] in
            guard let self else { return }
            self.push(fermionFiltersController(context: self.context))
        }
        menu.selectListStyle = { [weak self] in
            guard let self else { return }
            let russian = self.data.strings.baseLanguageCode == "ru"
            let settings = FermionSettings.shared
            let current = settings.value(.fermionListStyle)
            let titles = russian ? ["Скруглённые", "Компактные", "Прямые"] : ["Rounded", "Compact", "Square"]
            let actions = titles.enumerated().map { index, title in
                TextAlertAction(type: .genericAction, title: current == index ? "✓ " + title : title,
                    action: { settings.set(.fermionListStyle, index) })
            } + [TextAlertAction(type: .defaultAction, title: self.data.strings.Common_Cancel, action: {})]
            self.present(textAlertController(context: self.context, title: russian ? "Форма секций" : "Section shape",
                text: "", actions: actions, actionLayout: .vertical), in: .window(.root))
        }
        menu.selectEmblemFinish = { [weak self] in
            guard let self else { return }
            let russian = self.data.strings.baseLanguageCode == "ru"
            let selection = FermionSettings.shared.value(.fermionEmblemFinish)
            let actions = FermionEmblemFinish.allCases.map { finish in
                let title = finish.title(russian: russian)
                return TextAlertAction(type: .genericAction, title: selection == finish.rawValue ? "✓ " + title : title, action: {
                    FermionSettings.shared.set(.fermionEmblemFinish, finish.rawValue)
                })
            } + [TextAlertAction(type: .defaultAction, title: self.data.strings.Common_Cancel, action: {})]
            self.present(textAlertController(context: self.context, title: russian ? "Цвет эмблемы" : "Emblem finish", text: "",
                actions: actions, actionLayout: .vertical), in: .window(.root))
        }
        menu.selectAppIcon = { [weak self] in
            guard let self else { return }
            let russian = self.data.strings.baseLanguageCode == "ru"
            let bindings = self.context.sharedContext.applicationBindings
            let current = bindings.getAlternateIconName()
            let configured = Bundle.main.object(forInfoDictionaryKey: "CFBundleIcons") as? [String: Any]
            let alternate = configured?["CFBundleAlternateIcons"] as? [String: Any]
            let icons: [(String?, String)] = [
                (nil, russian ? "По умолчанию" : "Default"),
                ("FermionSlate", russian ? "Графит" : "Slate"),
                ("FermionMint", russian ? "Мята" : "Mint")
            ].filter { item in
                guard let name = item.0 else { return true }
                return alternate?[name] != nil
            }
            guard icons.count > 1 else {
                self.present(textAlertController(context: self.context, title: nil,
                    text: russian ? "В этой сборке доступна основная иконка." : "This build includes the default icon.",
                    actions: [TextAlertAction(type: .defaultAction, title: self.data.strings.Common_OK, action: {})]), in: .window(.root))
                return
            }
            let actions = icons.map { name, title in
                TextAlertAction(type: .genericAction, title: current == name ? "✓ " + title : title, action: { [weak self] in
                    guard current != name else { return }
                    bindings.requestSetAlternateIconName(name) { ok in
                        Queue.mainQueue().async { [weak self] in
                            guard let self, !ok else { return }
                            self.present(textAlertController(context: self.context, title: nil,
                                text: russian ? "iOS не удалось сменить иконку." : "iOS couldn’t change the icon.",
                                actions: [TextAlertAction(type: .defaultAction, title: self.data.strings.Common_OK, action: {})]), in: .window(.root))
                        }
                    }
                })
            } + [TextAlertAction(type: .defaultAction, title: self.data.strings.Common_Cancel, action: {})]
            self.present(textAlertController(context: self.context, title: russian ? "Иконка приложения" : "App icon",
                text: russian ? "Выбери вариант Fermion." : "Choose a Fermion icon.", actions: actions, actionLayout: .vertical), in: .window(.root))
        }
        menu.selectCodeFont = { [weak self] in
            guard let self else { return }
            let russian = self.data.strings.baseLanguageCode == "ru"
            let fonts = [russian ? "По умолчанию" : "Default", "SF Mono", "Courier New"]
            let settings = FermionSettings.shared
            let current = settings.value(.customMonoFont)
            let actions = fonts.enumerated().map { index, name in
                TextAlertAction(type: .genericAction, title: index == current ? "✓ " + name : name,
                                action: { settings.set(.customMonoFont, index) })
            } + [TextAlertAction(type: .defaultAction, title: self.data.strings.Common_Cancel, action: {})]
            self.present(textAlertController(context: self.context, title: russian ? "Шрифт кода" : "Code font",
                text: russian ? "Для блоков и строк кода в чатах." : "For code blocks and inline code in chats.", actions: actions, actionLayout: .vertical), in: .window(.root))
        }
        menu.exportAccountChats = { [weak self] in
            guard let self else { return }
            fermionPresentAccountExport(context: self.context, from: self)
        }
        menu.configureTextAssistant = { [weak self] in
            guard let self else { return }
            FermionTextAssistant.configure(context: self.context)
        }
        menu.configureTextPlugins = { [weak self] in
            guard let self else { return }
            FermionTextPluginsController.configure(context: self.context, source: self)
        }
        menu.openHistory = { [weak self] in
            guard let self else { return }
            self.push(fermionHistorySettingsController(context: self.context))
        }
        menu.openLolz = { [weak self] in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.context.sharedContext.mainWindow?.presentNative(FermionLolzChats.settings(russian: self.data.strings.baseLanguageCode == "ru"))
            }
        }
        menu.openProject = { [weak self] in
            self?.context.sharedContext.applicationBindings.openUrl("https://github.com/xevfy/fermion")
        }
        self.displayNode.view.insertSubview(menu, at: 0)
        self.menu = menu
    }

    override func containerLayoutUpdated(_ layout: ContainerViewLayout, transition: ContainedViewLayoutTransition) {
        super.containerLayoutUpdated(layout, transition: transition)
        guard let menu = self.menu else { return }
        let top = self.navigationLayout(layout: layout).navigationFrame.maxY
        let insets = layout.insets(options: [])
        let side = max(layout.safeInsets.left, layout.safeInsets.right)
        let blur = FermionSettings.shared.value(.fermionHeaderBlur)
        self.headerBlur.isHidden = !blur
        let blurStyle: UIBlurEffect.Style? = blur ? (self.data.theme.overallDarkAppearance ? .systemThinMaterialDark : .systemThinMaterialLight) : nil
        if self.headerBlurStyle != blurStyle {
            self.headerBlurStyle = blurStyle
            self.headerBlur.effect = blurStyle.map(UIBlurEffect.init(style:))
        }
        transition.updateFrame(view: self.headerBlur, frame: CGRect(x: 0, y: 0, width: layout.size.width, height: top))
        let oldTop = menu.contentInset.top
        let newTop = blur ? top : 0
        if oldTop != newTop {
            let offset = menu.contentOffset
            menu.contentInset.top = newTop
            menu.verticalScrollIndicatorInsets.top = newTop
            menu.contentOffset = CGPoint(x: offset.x, y: offset.y + oldTop - newTop)
        }
        menu.contentInset.bottom = self.page == .search ? layout.insets(options: [.input]).bottom : insets.bottom
        let origin = blur ? 0 : top
        transition.updateFrame(view: menu, frame: CGRect(x: side, y: origin, width: max(0, layout.size.width - 2 * side), height: max(0, layout.size.height - origin)))
    }
}
