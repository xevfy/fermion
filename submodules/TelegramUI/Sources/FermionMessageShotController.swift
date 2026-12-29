import Foundation
import UIKit
import Photos
import AsyncDisplayKit
import Postbox
import Display
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import ChatMessageItem
import ChatMessageItemImpl
import ChatMessageItemCommon
import ChatMessageItemView
import ChatMessageBackground
import ChatMessageDateAndStatusNode
import WallpaperBackgroundNode
import PhotoResources

func fermionCanCaptureMessage(_ message: Message) -> Bool {
    return message.id.namespace == Namespaces.Message.Cloud
        && !message.isCopyProtected()
        && !message.containsSecretMedia
        && message.paidContent == nil
        && !message.attributes.contains { $0 is AutoremoveTimeoutMessageAttribute || $0 is AutoclearTimeoutMessageAttribute }
        && !message.media.contains { $0 is TelegramMediaAction || $0 is TelegramMediaExpiredContent || $0 is TelegramMediaPoll }
        && (!message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || message.media.contains { $0 is TelegramMediaImage || $0 is TelegramMediaFile })
}

extension ChatControllerImpl {
    func openFermionMessageShot(messageId: MessageId? = nil) {
        let selection = self.presentationInterfaceState.interfaceState.selectionState?.selectedIds
        guard let ids = messageId.map({ Set([$0]) }) ?? selection, !ids.isEmpty else { return }
        guard !self.presentationInterfaceState.copyProtectionEnabled else { return }
        let postbox = self.context.account.postbox
        let selected = postbox.transaction { transaction -> ([Message], Set<MessageId>) in
            let messages = ids.compactMap { transaction.getMessage($0) }.filter(fermionCanCaptureMessage).sorted { $0.index < $1.index }
            let peerIds = Set(messages.map { $0.id.peerId })
            var readStates: [PeerId: CombinedPeerReadState] = [:]
            for peerId in peerIds {
                readStates[peerId] = transaction.getCombinedPeerReadState(peerId)
            }
            let readIds = Set(messages.compactMap { message in
                readStates[message.id.peerId]?.isOutgoingMessageIndexRead(message.index) == true ? message.id : nil
            })
            return (messages, readIds)
        }
        let threadReadState = self.context.chatLocationOutgoingReadState(for: self.chatLocation, contextHolder: self.chatLocationContextHolder)
        let _ = (combineLatest(selected, threadReadState)
        |> take(1)
        |> deliverOnMainQueue).start(next: { [weak self] result, threadReadThrough in
            guard let self, !self.presentationInterfaceState.copyProtectionEnabled,
                  self.presentationInterfaceState.interfaceState.selectionState?.selectedIds == selection else { return }
            let (messages, readIds) = result
            let history = self.chatDisplayNode.historyNode
            let items = history.fermionMessageShotItems(messages: messages, readIds: readIds, threadReadThrough: threadReadThrough)
            let wallpaper = items.isEmpty ? nil : self.fermionChatWallpaper()
            let controller = FermionMessageShotController(
                items: items, sourceSize: history.bounds.size, insets: history.insets,
                omitted: ids.count - messages.count, presentation: self.presentationData, wallpaper: wallpaper,
                didExport: { [weak self] in
                    guard let self, messageId == nil, self.presentationInterfaceState.interfaceState.selectionState?.selectedIds == ids else { return }
                    self.interfaceInteraction?.cancelMessageSelection(.immediate)
                }
            )
            self.context.sharedContext.mainWindow?.presentNative(UINavigationController(rootViewController: controller))
        })
    }

    private func fermionChatWallpaper() -> UIImage? {
        // Only snapshot the wallpaper, never the history or its overlays. In particular,
        // pattern wallpapers have no standalone image in chatControllerBackgroundImage.
        let view = self.chatDisplayNode.backgroundNode.view
        if view.window != nil, !view.bounds.isEmpty, !view.isHidden, view.alpha > 0.0 {
            var drawn = false
            let image = UIGraphicsImageRenderer(size: view.bounds.size).image { _ in
                drawn = view.drawHierarchy(in: CGRect(origin: .zero, size: view.bounds.size), afterScreenUpdates: false)
            }
            if drawn { return image }
        }
        return chatControllerBackgroundImage(theme: self.presentationData.theme,
            wallpaper: self.presentationData.chatWallpaper, mediaBox: self.context.account.postbox.mediaBox, knockoutMode: false)
    }
}

private struct ShotOptions {
    var names: Bool
    var avatars: Bool
    var status = true
    var wallpaper = true
}

private struct ShotRow {
    let item: ChatMessageItemImpl
    let avatar: ChatMessageAvatarHeader?
    let avatarOnRight: Bool

    static func isDirect(_ source: ChatMessageItemImpl) -> Bool {
        let id = source.message.id.peerId
        return id != source.context.account.peerId && source.message.peers[id] is TelegramUser
    }

    init(_ source: ChatMessageItemImpl, options: ShotOptions) {
        let message = source.message
        let direct = Self.isDirect(source)
        let incoming = source.content.effectivelyIncoming(source.context.account.peerId)
        var header: ChatMessageAvatarHeader?
        if options.avatars {
            header = source.headers.compactMap { $0 as? ChatMessageAvatarHeader }.first
            if header == nil, direct, let peer = message.author {
                header = ChatMessageAvatarHeader(timestamp: message.timestamp, peerId: peer.id, peer: peer,
                    messageReference: MessageReference(message), message: message, presentationData: source.presentationData,
                    context: source.context, controllerInteraction: source.controllerInteraction, storyStats: nil)
            }
        }
        self.avatar = header
        self.avatarOnRight = header != nil && !incoming
        // Group chats keep Telegram's usual author rules. In a direct chat both
        // participants can opt into a name on the first bubble of each run.
        let author: Bool? = options.names ? (direct ? true : nil) : false
        self.item = ChatMessageItemImpl(presentationData: source.presentationData, context: source.context,
            chatLocation: source.chatLocation, associatedData: source.associatedData,
            controllerInteraction: source.controllerInteraction, content: source.content, disableDate: true,
            fermionShot: (author, header != nil && incoming))
    }
}

private struct ShotPage {
    let url: URL
    let size: CGSize
}

private final class ShotFiles {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Fermion-Shot-" + UUID().uuidString, isDirectory: true)
    deinit { try? FileManager.default.removeItem(at: directory) }
}

// Own exactly one page of nodes at a time. A new combination of switches gets
// a new renderer and directory, so an old completion can never replace its pages.
private final class ShotRenderer {
    private struct Layout {
        let node: ListViewItemNode
        let height: CGFloat
        let apply: () -> Void
    }

    private let rows: [ShotRow]
    private let size: CGSize
    private let insets: UIEdgeInsets
    private let wallpaper: UIImage?
    private let showStatus: Bool
    private let scale: CGFloat
    private let margin: CGFloat = 10
    private var start = 0
    private var layouts: [Layout] = []
    private var height: CGFloat = 0
    private var pages: [ShotPage] = []
    private let files = ShotFiles()
    private let photoPreparation = MetaDisposable()
    var progress: ((Int, Int) -> Void)?
    var complete: (([ShotPage], ShotFiles) -> Void)?
    var failed: (() -> Void)?

    init(items: [ChatMessageItemImpl], size: CGSize, insets: UIEdgeInsets, wallpaper: UIImage?, options: ShotOptions) {
        self.rows = items.map { ShotRow($0, options: options) }
        self.size = size
        self.insets = insets
        self.wallpaper = options.wallpaper ? wallpaper : nil
        self.showStatus = options.status
        self.scale = min(UIScreen.main.scale, 2048 / max(1, size.width))
    }

    deinit {
        self.photoPreparation.dispose()
    }

    func run() {
        guard !rows.isEmpty, size.width > 100, size.height > 0,
              (try? FileManager.default.createDirectory(at: files.directory, withIntermediateDirectories: false)) != nil else {
            failed?()
            return
        }
        layoutNext()
    }

    private func neighbors(at index: Int, last: Bool) -> ListViewItemNeighbors {
        // The detached preview uses the same inverted list order as the main chat.
        return ListViewItemNeighbors(
            previous: last ? nil : rows[index + 1].item.neighborDescriptor,
            next: index == start ? nil : rows[index - 1].item.neighborDescriptor
        )
    }

    private func layoutNext(endPage: Bool = false) {
        let index = start + layouts.count
        let row = rows[index]
        let last = endPage || index == rows.count - 1
        let right = insets.right + (row.avatarOnRight ? ChatMessageItemLayoutConstants.default.avatarInset : 0)
        let params = ListViewItemLayoutParams(width: size.width, leftInset: insets.left, rightInset: right,
                                              availableHeight: size.height, isStandalone: true)
        row.item.nodeConfiguredForParams(async: { $0() }, params: params, synchronousLoads: true,
            neighbors: neighbors(at: index, last: last)) { [weak self] node, apply in
            guard let self else { return }
            let h = node.contentSize.height
            guard h.isFinite, h > 0 else {
                self.failed?()
                return
            }
            // Limit both the pixel count and the long edge. Never split one message or album.
            let pageLimit = min(6144 / self.scale, 8_000_000 / (self.size.width * self.scale * self.scale))
            if !endPage, !self.layouts.isEmpty, self.height + h + self.margin * 2 > pageLimit {
                // Relayout both sides of the break so the last bubble has its tail and
                // the first bubble on the next page has its own author again.
                self.height -= self.layouts.removeLast().height
                self.layoutNext(endPage: true)
                return
            }
            self.layouts.append(Layout(node: node, height: h, apply: { apply().1(ListViewItemApply()) }))
            self.height += h
            self.progress?(index + 1, self.rows.count)
            if last {
                self.preparePage()
            } else {
                self.layoutNext()
            }
        }
    }

    private func preparePage() {
        let pageSize = CGSize(width: size.width, height: ceil(height + 2 * margin))
        var y = margin
        var avatars: [(ListViewItemHeaderNode, CGFloat)] = []
        var photoIds = Set<MediaId>()
        var photos: [Signal<Void, NoError>] = []
        var hasMedia = false
        for (offset, layout) in layouts.enumerated() {
            let index = start + offset
            let row = rows[index]
            for (message, _) in row.item.content {
                for media in message.effectiveMedia {
                    hasMedia = true
                    if let image = media as? TelegramMediaImage, photoIds.insert(image.imageId).inserted {
                        photos.append(chatMessagePhotoDatas(postbox: row.item.context.account.postbox, userLocation: .peer(message.id.peerId),
                            photoReference: .message(message: MessageReference(message), media: image), autoFetchFullSize: true, tryAdditionalRepresentations: true)
                        |> filter { $0._3 && $0._1 != nil }
                        |> take(1)
                        |> map { _ in () })
                    }
                }
            }
            let node = layout.node
            node.transform = CATransform3DIdentity
            node.frame = CGRect(x: 0, y: 0, width: size.width, height: layout.height)
            layout.apply()
            node.visibility = .visible(1, node.bounds)
            node.updateAbsoluteRect(CGRect(x: 0, y: pageSize.height - y - layout.height,
                                          width: size.width, height: layout.height), within: pageSize)
            node.layer.layoutIfNeeded()
            y += layout.height
            if let header = row.avatar {
                let last = offset == layouts.count - 1
                if !last, let next = rows[index + 1].avatar, header.combinesWith(other: next),
                   row.avatarOnRight == rows[index + 1].avatarOnRight { continue }
                let avatar = header.node(synchronousLoad: true)
                avatar.transform = CATransform3DIdentity
                let avatarSize = CGSize(width: size.width, height: header.height)
                avatar.frame = CGRect(origin: .zero, size: avatarSize)
                let left = row.avatarOnRight ? size.width - insets.right - header.height - 14 : insets.left
                avatar.updateLayout(size: avatarSize, leftInset: left, rightInset: insets.right, transition: .immediate)
                avatars.append((avatar, y - header.height))
            }
        }
        // The native nodes receive the same image data. Wait within this page's
        // budget and let their display updates finish before rasterizing it.
        let photoReady: Signal<Never, NoError>
        if photos.isEmpty {
            photoReady = .complete()
        } else {
            photoReady = combineLatest(photos) |> ignoreValues
        }
        let displayDelay: Double = hasMedia || !avatars.isEmpty ? 0.12 : 0
        self.photoPreparation.set((photoReady
        |> timeout(1.5, queue: .mainQueue(), alternate: .complete())
        |> deliverOnMainQueue).start(completed: { [weak self] in
            Queue.mainQueue().after(displayDelay) { [weak self] in
                self?.drawPage(size: pageSize, avatars: avatars)
            }
        }))
    }

    private func prepareForSnapshot(_ node: ASDisplayNode, root: CALayer, y: CGFloat,
                                    pageHeight: CGFloat, graphics: PrincipalThemeEssentialGraphics) {
        if !showStatus, node is ChatMessageDateAndStatusNode {
            node.isHidden = true
            return
        }
        if let bubble = node as? ChatMessageBackground, let type = bubble.type {
            // Animated gradients normally arrive through a wallpaper portal. The theme's
            // static image is transparent inside that shape, even with no portal attached.
            // Use the same stretchable mask, including merged corners and the tail.
            let gradient: UIImage?
            switch type {
            case .incoming: gradient = graphics.incomingBubbleGradientImage
            case .outgoing: gradient = graphics.outgoingBubbleGradientImage
            case .none: gradient = nil
            }
            if let gradient, let mask = bubbleMaskForType(type, graphics: graphics) {
                let frame = bubble.bounds.insetBy(dx: -1, dy: -1)
                let fill = UIView(frame: frame)
                let shape = UIImageView(image: mask)
                shape.frame = fill.bounds
                fill.mask = shape
                let strip = UIImageView(image: gradient)
                let top = y + bubble.layer.convert(frame, to: root).minY
                let span = max(size.height, pageHeight)
                strip.frame = CGRect(x: 0, y: -top - (span - pageHeight) / 2, width: frame.width, height: span)
                fill.addSubview(strip)
                bubble.view.insertSubview(fill, at: 0)
            }
        }
        for child in node.subnodes ?? [] {
            prepareForSnapshot(child, root: root, y: y, pageHeight: pageHeight, graphics: graphics)
        }
    }

    private func drawPage(size pageSize: CGSize, avatars: [(ListViewItemHeaderNode, CGFloat)]) {
        let first = rows[start].item.presentationData
        var y = margin
        var layers: [(CALayer, CGFloat)] = []
        for (offset, layout) in layouts.enumerated() {
            let node = layout.node
            let data = rows[start + offset].item.presentationData
            let graphics = PresentationResourcesChat.principalGraphics(theme: data.theme.theme,
                wallpaper: data.theme.wallpaper, bubbleCorners: data.chatBubbleCorners)
            node.layer.layoutIfNeeded()
            node.recursivelyEnsureDisplaySynchronously(true)
            if !showStatus { (node as? ChatMessageItemView)?.getStatusNode()?.isHidden = true }
            prepareForSnapshot(node, root: node.layer, y: y, pageHeight: pageSize.height, graphics: graphics)
            layers.append((node.layer, y))
            y += layout.height
        }
        for (node, top) in avatars {
            node.layer.layoutIfNeeded()
            node.recursivelyEnsureDisplaySynchronously(true)
            layers.append((node.layer, top))
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = min(scale, 8192 / pageSize.height, sqrt(10_000_000 / (pageSize.width * pageSize.height)))
        format.opaque = true
        format.preferredRange = .standard
        let image = UIGraphicsImageRenderer(size: pageSize, format: format).image { renderer in
            first.theme.theme.list.blocksBackgroundColor.setFill()
            renderer.fill(CGRect(origin: .zero, size: pageSize))
            if let wallpaper, wallpaper.size.width > 0, wallpaper.size.height > 0 {
                let factor = max(pageSize.width / wallpaper.size.width, pageSize.height / wallpaper.size.height)
                let width = wallpaper.size.width * factor
                let height = wallpaper.size.height * factor
                wallpaper.draw(in: CGRect(x: (pageSize.width - width) / 2, y: (pageSize.height - height) / 2,
                                          width: width, height: height))
            }
            for (layer, top) in layers {
                let context = renderer.cgContext
                context.saveGState()
                context.translateBy(x: 0, y: (top * format.scale).rounded() / format.scale)
                layer.render(in: context)
                context.restoreGState()
            }
        }
        start += layouts.count
        layouts.removeAll()
        height = 0

        let url = files.directory.appendingPathComponent("Fermion-\(pages.count + 1).png")
        DispatchQueue.global(qos: .userInitiated).async { [weak self, files] in
            let saved = autoreleasepool { () -> Bool in
                guard let data = image.pngData() else { return false }
                return (try? data.write(to: url, options: .atomic)) != nil
            }
            DispatchQueue.main.async { [weak self, files] in
                guard let self else { return }
                guard saved else {
                    self.failed?()
                    return
                }
                self.pages.append(ShotPage(url: url, size: pageSize))
                if self.start < self.rows.count {
                    self.layoutNext()
                } else {
                    self.complete?(self.pages, files)
                }
            }
        }
    }
}

private final class FermionMessageShotController: UITableViewController {
    private final class PageCell: UITableViewCell {
        let preview = UIImageView()

        override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
            super.init(style: style, reuseIdentifier: reuseIdentifier)
            self.selectionStyle = .none
            self.backgroundColor = .clear
            self.preview.contentMode = .scaleAspectFit
            self.preview.layer.cornerRadius = 12
            self.preview.layer.cornerCurve = .continuous
            self.preview.clipsToBounds = true
            self.contentView.addSubview(self.preview)
        }

        required init?(coder: NSCoder) { return nil }

        override func layoutSubviews() {
            super.layoutSubviews()
            self.preview.frame = contentView.bounds.insetBy(dx: 0, dy: 5)
        }

        override func prepareForReuse() {
            super.prepareForReuse()
            preview.image = nil
        }
    }

    private let items: [ChatMessageItemImpl]
    private let sourceSize: CGSize
    private let insets: UIEdgeInsets
    private let wallpaper: UIImage?
    private let didExport: () -> Void
    private let omitted: Int
    private let presentation: PresentationData
    private var options: ShotOptions
    private var renderer: ShotRenderer?
    private var files: ShotFiles?
    private var pages: [ShotPage] = []
    private let status = UILabel()
    private var copyButton: UIBarButtonItem!
    private var shareButton: UIBarButtonItem!
    private var savingPhotos = false

    init(items: [ChatMessageItemImpl], sourceSize: CGSize, insets: UIEdgeInsets, omitted: Int,
         presentation: PresentationData, wallpaper: UIImage?, didExport: @escaping () -> Void) {
        self.items = items
        self.sourceSize = sourceSize
        self.insets = insets
        self.omitted = omitted
        self.presentation = presentation
        self.wallpaper = wallpaper
        self.didExport = didExport
        let group = items.contains { $0.headers.contains { $0 is ChatMessageAvatarHeader } }
        let settings = FermionSettings.shared
        self.options = ShotOptions(names: group && settings.value(.shotNames), avatars: group && settings.value(.shotAvatars),
                                   status: settings.value(.shotStatus), wallpaper: wallpaper != nil && settings.value(.shotWallpaper))
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) { return nil }

    private func tr(_ russian: String, _ english: String) -> String {
        presentation.strings.baseLanguageCode == "ru" ? russian : english
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = tr("Снимок", "Screenshot")
        overrideUserInterfaceStyle = presentation.theme.overallDarkAppearance ? .dark : .light
        navigationController?.navigationBar.tintColor = presentation.theme.list.itemAccentColor
        navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .close, target: self, action: #selector(close))
        copyButton = UIBarButtonItem(image: UIImage(systemName: "doc.on.doc"), style: .plain, target: self, action: #selector(copyImage))
        copyButton.accessibilityLabel = tr("Скопировать снимок", "Copy screenshot")
        let actions = [
            UIAction(title: tr("Поделиться", "Share"), image: UIImage(systemName: "square.and.arrow.up")) { [weak self] _ in
                self?.share()
            },
            UIAction(title: tr("Сохранить в Фото", "Save to Photos"), image: UIImage(systemName: "photo")) { [weak self] _ in
                self?.saveToPhotos()
            }
        ]
        shareButton = UIBarButtonItem(image: UIImage(systemName: "square.and.arrow.up"), menu: UIMenu(children: actions))
        shareButton.accessibilityLabel = tr("Экспорт снимка", "Export screenshot")
        navigationItem.rightBarButtonItems = [shareButton, copyButton]
        tableView.backgroundColor = presentation.theme.list.blocksBackgroundColor
        tableView.separatorColor = presentation.theme.list.itemBlocksSeparatorColor
        tableView.rowHeight = UITableView.automaticDimension
        tableView.register(PageCell.self, forCellReuseIdentifier: "preview")
        status.font = .preferredFont(forTextStyle: .footnote)
        status.textColor = presentation.theme.list.itemSecondaryTextColor
        status.textAlignment = .center
        status.numberOfLines = 2
        status.frame = CGRect(x: 0, y: 0, width: tableView.bounds.width, height: 48)
        tableView.tableFooterView = status
        refresh()
    }

    private func refresh() {
        renderer = nil
        pages = []
        files = nil
        shareButton.isEnabled = false
        copyButton.isEnabled = false
        tableView.reloadData()
        guard !items.isEmpty else {
            status.text = tr("Нет доступных для снимка сообщений.", "No selected messages can be included.")
            return
        }
        status.text = tr("Подготовка снимка…", "Preparing screenshot…")
        let renderer = ShotRenderer(items: items, size: sourceSize, insets: insets, wallpaper: wallpaper, options: options)
        self.renderer = renderer
        renderer.progress = { [weak self] done, total in
            guard let self else { return }
            self.status.text = self.tr("Подготовка снимка · \(done) из \(total)", "Preparing screenshot · \(done) of \(total)")
        }
        renderer.failed = { [weak self] in
            guard let self else { return }
            self.renderer = nil
            self.status.text = self.tr("Не удалось создать снимок.", "Couldn’t create screenshot.")
        }
        renderer.complete = { [weak self] pages, files in
            guard let self else { return }
            self.renderer = nil
            self.files = files
            self.pages = pages
            self.copyButton.isEnabled = !pages.isEmpty
            self.shareButton.isEnabled = !pages.isEmpty
            self.status.text = nil
            self.tableView.reloadData()
        }
        renderer.run()
    }

    private var settings: [(String, WritableKeyPath<ShotOptions, Bool>)] {
        var result: [(String, WritableKeyPath<ShotOptions, Bool>)] = []
        if wallpaper != nil { result.append((tr("Обои чата", "Chat wallpaper"), \.wallpaper)) }
        result.append((tr("Имена авторов", "Author names"), \.names))
        result.append((tr("Аватары", "Avatars"), \.avatars))
        result.append((tr("Время и статус", "Time and status"), \.status))
        return result
    }

    override func numberOfSections(in tableView: UITableView) -> Int { items.isEmpty ? 0 : 2 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? settings.count : pages.count
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        guard section == 1, !pages.isEmpty else { return nil }
        return pages.count == 1 ? tr("Предпросмотр", "Preview") : tr("Снимков · \(pages.count)", "Screenshots · \(pages.count)")
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        guard section == 0, omitted > 0 else { return nil }
        return tr("Пропущено сообщений · \(omitted)", "Skipped messages · \(omitted)")
    }

    override func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        guard indexPath.section == 1 else { return UITableView.automaticDimension }
        let size = pages[indexPath.row].size
        let width = tableView.bounds.width - tableView.layoutMargins.left - tableView.layoutMargins.right
        return ceil(max(1, width) * size.height / size.width) + 10
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if indexPath.section == 0 {
            let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
            cell.backgroundColor = presentation.theme.list.itemBlocksBackgroundColor
            cell.selectionStyle = .none
            let (title, key) = settings[indexPath.row]
            cell.textLabel?.text = title
            cell.textLabel?.font = .preferredFont(forTextStyle: .body)
            cell.textLabel?.textColor = presentation.theme.list.itemPrimaryTextColor
            let toggle = UISwitch()
            toggle.tag = indexPath.row
            toggle.accessibilityLabel = title
            toggle.isOn = options[keyPath: key]
            toggle.addTarget(self, action: #selector(optionChanged), for: .valueChanged)
            cell.accessoryView = toggle
            return cell
        }
        let cell = tableView.dequeueReusableCell(withIdentifier: "preview", for: indexPath) as! PageCell
        cell.separatorInset = UIEdgeInsets(top: 0, left: tableView.bounds.width, bottom: 0, right: 0)
        // The share sheet receives these exact PNGs. There is no separate preview layout.
        cell.preview.image = UIImage(contentsOfFile: pages[indexPath.row].url.path)
        return cell
    }

    @objc private func optionChanged(_ sender: UISwitch) {
        options[keyPath: settings[sender.tag].1] = sender.isOn
        refresh()
    }

    @objc private func close() { dismiss(animated: true) }

    @objc private func copyImage() {
        guard !pages.isEmpty, renderer == nil, !savingPhotos else { return }
        var items: [[String: Any]] = []
        for page in pages {
            guard let data = try? Data(contentsOf: page.url, options: .mappedIfSafe) else {
                showExportError(tr("Не удалось скопировать снимок.", "Couldn’t copy the screenshot."))
                return
            }
            items.append(["public.png": data])
        }
        UIPasteboard.general.items = items
        didExport()
        close()
    }

    private func share() {
        guard let files, !pages.isEmpty, renderer == nil, !savingPhotos else { return }
        let share = UIActivityViewController(activityItems: pages.map(\.url), applicationActivities: nil)
        share.popoverPresentationController?.barButtonItem = shareButton
        share.completionWithItemsHandler = { [weak self, files] _, completed, _, error in
            withExtendedLifetime(files) {}
            guard completed, error == nil else { return }
            DispatchQueue.main.async {
                guard let self else { return }
                self.didExport()
                self.close()
            }
        }
        present(share, animated: true)
    }

    private func saveToPhotos() {
        guard let files, !pages.isEmpty, renderer == nil, !savingPhotos else { return }
        let urls = pages.map(\.url)
        setSavingPhotos(true)

        Task { [self, files] in
            defer { withExtendedLifetime(files) {} }
            let permission = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard permission == .authorized || permission == .limited else {
                setSavingPhotos(false)
                showExportError(tr("Разреши добавление фото в настройках iOS.", "Allow adding photos in iOS Settings."))
                return
            }
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    for url in urls {
                        let asset = PHAssetCreationRequest.forAsset()
                        asset.addResource(with: .photo, fileURL: url, options: nil)
                    }
                }
                setSavingPhotos(false)
                didExport()
                close()
            } catch {
                setSavingPhotos(false)
                showExportError(tr("Не удалось сохранить снимок.", "Couldn’t save the screenshot."))
            }
        }
    }

    private func showExportError(_ message: String) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: presentation.strings.Common_OK, style: .default))
        present(alert, animated: true)
    }

    private func setSavingPhotos(_ saving: Bool) {
        savingPhotos = saving
        isModalInPresentation = saving
        tableView.isUserInteractionEnabled = !saving
        navigationItem.leftBarButtonItem?.isEnabled = !saving
        shareButton.isEnabled = !saving
        copyButton.isEnabled = !saving && !pages.isEmpty
        title = saving ? tr("Сохранение в Фото…", "Saving to Photos…") : tr("Снимок", "Screenshot")
    }
}
