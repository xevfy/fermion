import UIKit

@MainActor
public enum FermionLolzChats {
    nonisolated static let statusChanged = Notification.Name("FermionLolzChatsStatusChanged")
    private nonisolated static let enabledKey = "fermion.lolzChatsEnabled"

    nonisolated static var isEnabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }

    fileprivate static func setEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: enabledKey)
        NotificationCenter.default.post(name: statusChanged, object: nil)
    }

    public static func settings(russian: Bool) -> UIViewController {
        UINavigationController(rootViewController: LolzSettingsController(russian: russian))
    }

    static func open(russian: Bool) -> UIViewController {
        guard let token = FermionLolzToken.load() else { return settings(russian: russian) }
        return UINavigationController(rootViewController: LolzInboxController(api: FermionLolzAPI(token: token), russian: russian))
    }

    fileprivate static func save(_ token: String) throws {
        let replacing = FermionLolzToken.load() != token
        try FermionLolzToken.store(token)
        if replacing {
            setEnabled(false)
        }
    }

    fileprivate static func disconnect() throws {
        try FermionLolzToken.remove()
        setEnabled(false)
    }
}

private class LolzTableController: UITableViewController {
    let russian: Bool

    init(russian: Bool, style: UITableView.Style = .plain) {
        self.russian = russian
        super.init(style: style)
    }

    required init?(coder: NSCoder) { return nil }

    func title(_ ru: String, _ en: String) -> String { russian ? ru : en }

    func showError(_ error: Error, profileOnly: Bool = false) {
        let message: String
        switch error {
        case FermionLolzAPI.Failure.access:
            message = profileOnly
                ? title("Проверь токен и право read.", "Check the token and its read scope.")
                : title("Проверь токен и права read, conversate и post.", "Check the token and its read, conversate, and post scopes.")
        case FermionLolzAPI.Failure.response(404):
            message = title("Lolz API вернул 404. Раздел личных сообщений сейчас недоступен.", "Lolz API returned 404. Conversations are currently unavailable.")
        case FermionLolzAPI.Failure.rateLimited:
            message = title("Слишком много запросов. Повтори позже.", "Too many requests. Try again later.")
        case FermionLolzAPI.Failure.response(let code):
            message = title("Lolz API вернул HTTP \(code).", "Lolz API returned HTTP \(code).")
        case let error as URLError:
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost:
                message = title("Соединение с интернетом недоступно.", "The internet connection is unavailable.")
            case .timedOut:
                message = title("Lolz не ответил вовремя. Повтори запрос.", "Lolz timed out. Try again.")
            default:
                message = title("Не удалось подключиться к Lolz (сетевая ошибка \(error.code.rawValue)).",
                                "Couldn’t connect to Lolz (network error \(error.code.rawValue)).")
            }
        case is DecodingError:
            message = title("Lolz ответил, но формат профиля не удалось прочитать.",
                            "Lolz replied, but the profile response couldn’t be read.")
        case FermionLolzAPI.Failure.storage:
            message = title("Не удалось обновить токен в Связке ключей.", "Couldn’t update the token in Keychain.")
        default:
            message = title("Не удалось получить ответ от Lolz. Повтори позже.", "Couldn’t get a response from Lolz. Try again later.")
        }
        let alert = UIAlertController(title: "Lolz", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        if viewIfLoaded?.window != nil && presentedViewController == nil { present(alert, animated: true) }
    }

    @objc func close() { dismiss(animated: true) }

    func row(_ identifier: String, text: String, subtitle: String? = nil, accessory: UITableViewCell.AccessoryType = .none) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: identifier) ?? UITableViewCell(style: .subtitle, reuseIdentifier: identifier)
        cell.textLabel?.text = text
        cell.textLabel?.numberOfLines = 0
        cell.detailTextLabel?.text = subtitle
        cell.detailTextLabel?.numberOfLines = 0
        cell.accessoryType = accessory
        return cell
    }
}

private final class LolzProfileNameView: UIView {
    private let colors: [UIColor]
    private let label = UILabel()
    private let gradient = CAGradientLayer()

    init(name: String, markup: String?) {
        self.colors = Self.nicknameColors(markup ?? "")
        super.init(frame: .zero)
        isAccessibilityElement = true
        accessibilityLabel = name
        accessibilityTraits = [.header]
        label.font = .preferredFont(forTextStyle: .title1).withWeight(.bold)
        label.text = name
        label.textAlignment = .center
        label.numberOfLines = 0
        label.lineBreakMode = .byCharWrapping
        label.adjustsFontForContentSizeCategory = true
        label.isAccessibilityElement = false
        if colors.count > 1 {
            label.textColor = .white
            gradient.startPoint = CGPoint(x: 0, y: 0.5)
            gradient.endPoint = CGPoint(x: 1, y: 0.5)
            gradient.colors = colors.map(\.cgColor)
            layer.addSublayer(gradient)
            gradient.mask = label.layer
        } else {
            label.textColor = colors.first ?? .label
            addSubview(label)
        }
        setContentCompressionResistancePriority(.required, for: .vertical)
    }

    required init?(coder: NSCoder) { return nil }

    override var intrinsicContentSize: CGSize {
        let measured = label.sizeThatFits(CGSize(width: bounds.width > 0 ? bounds.width : 300, height: CGFloat.greatestFiniteMagnitude))
        return CGSize(width: ceil(measured.width), height: ceil(measured.height))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = bounds
        gradient.frame = bounds
        if label.preferredMaxLayoutWidth != bounds.width {
            label.preferredMaxLayoutWidth = bounds.width
            invalidateIntrinsicContentSize()
        }
    }

    private static func nicknameColors(_ markup: String) -> [UIColor] {
        let style = String(markup.prefix(4096))
        if let begin = style.range(of: "linear-gradient(", options: .caseInsensitive) {
            let body = style[begin.upperBound...].prefix(while: { $0 != ";" && $0 != "\"" })
            if let regex = try? NSRegularExpression(pattern: #"rgb\(\s*(\d{1,3})\s*,\s*(\d{1,3})\s*,\s*(\d{1,3})\s*\)"#, options: .caseInsensitive) {
                let text = String(body)
                let ns = text as NSString
                let colors = regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).prefix(8).compactMap { match -> UIColor? in
                    let rgb = (1...3).compactMap { Int(ns.substring(with: match.range(at: $0))) }
                    guard rgb.count == 3, rgb.allSatisfy({ $0 <= 255 }) else { return nil }
                    return UIColor(red: CGFloat(rgb[0]) / 255, green: CGFloat(rgb[1]) / 255, blue: CGFloat(rgb[2]) / 255, alpha: 1)
                }
                if !colors.isEmpty { return colors }
            }
        }
        if let match = style.range(of: #"(?i)(?:^|[\s;"])(?:color):\s*#[0-9a-f]{6}\b"#, options: .regularExpression),
           let hex = UInt32(style[match].suffix(6), radix: 16) {
            return [UIColor(red: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                            blue: CGFloat(hex & 255) / 255, alpha: 1)]
        }
        return []
    }
}

private extension UIFont {
    func withWeight(_ weight: UIFont.Weight) -> UIFont {
        let descriptor = fontDescriptor.addingAttributes([.traits: [UIFontDescriptor.TraitKey.weight: weight]])
        return UIFont(descriptor: descriptor, size: 0)
    }
}

private final class LolzSettingsController: LolzTableController {
    private var profile: FermionLolzAPI.Profile?
    private var avatar: UIImage?
    private var loading = false
    private var prompted = false
    private var profileFailed = false
    private var enablingChats = false
    private var chatsFailure: String?
    private var scopes: Set<String>? {
        FermionLolzToken.load().flatMap(FermionLolzToken.declaredScopes)
    }

    init(russian: Bool) { super.init(russian: russian, style: .insetGrouped) }
    required init?(coder: NSCoder) { return nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Lolz"
        if navigationController?.viewControllers.first === self {
            navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .close, target: self, action: #selector(close))
        }
        refreshControl = UIRefreshControl()
        refreshControl?.addTarget(self, action: #selector(refresh), for: .valueChanged)
        refresh()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !prompted && FermionLolzToken.load() == nil {
            prompted = true
            askForToken()
        }
    }

    override func numberOfSections(in tableView: UITableView) -> Int { 2 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? 1 : (FermionLolzToken.load() == nil ? 1 : 3)
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if indexPath.section == 0 { return profileCell() }
        if indexPath.row == 0 {
            return row("token", text: FermionLolzToken.load() == nil ? title("Ввести токен", "Enter token") : title("Заменить токен", "Replace token"),
                       accessory: .disclosureIndicator)
        }
        if indexPath.row == 1 {
            let subtitle: String
            if scopes?.contains("conversate") == false {
                subtitle = title("Для личных чатов добавь право conversate.", "Add the conversate scope to enable private chats.")
            } else if let chatsFailure {
                subtitle = chatsFailure
            } else if enablingChats {
                subtitle = title("Проверяю доступ к беседам…", "Checking conversation access…")
            } else if scopes?.contains("post") == false {
                subtitle = title("Только чтение. Для отправки нужно право post.", "Read-only. Sending requires the post scope.")
            } else {
                subtitle = title("Показывать личные беседы в папке Lolz.", "Show private conversations in the Lolz folder.")
            }
            let cell = row("chats", text: title("Личные чаты", "Private chats"), subtitle: subtitle)
            let toggle = UISwitch()
            toggle.isOn = FermionLolzChats.isEnabled
            toggle.isEnabled = !enablingChats && !loading && scopes?.contains("conversate") != false
            toggle.accessibilityLabel = cell.textLabel?.text
            toggle.accessibilityHint = subtitle
            toggle.addTarget(self, action: #selector(toggleChats), for: .valueChanged)
            cell.accessoryView = toggle
            cell.selectionStyle = .none
            return cell
        }
        let cell = row("disconnect", text: title("Отключить аккаунт", "Disconnect account"))
        cell.textLabel?.textColor = .systemRed
        return cell
    }

    private func profileCell() -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.selectionStyle = .none
        let stack = UIStackView()
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        cell.contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 22),
            stack.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -22),
            stack.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor, constant: -18)
        ])

        let image = UIImageView(image: avatar ?? UIImage(named: "FermionLolz/Logo"))
        image.layer.cornerRadius = profile == nil ? 18 : 35
        image.clipsToBounds = true
        image.contentMode = .scaleAspectFill
        image.widthAnchor.constraint(equalToConstant: 70).isActive = true
        image.heightAnchor.constraint(equalTo: image.widthAnchor).isActive = true
        stack.addArrangedSubview(image)

        if let profile {
            let name = LolzProfileNameView(name: profile.username, markup: profile.usernameHtml)
            stack.addArrangedSubview(name)
            name.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor).isActive = true

            let custom = profile.customTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let userTitle = profile.userTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let status = custom.isEmpty ? userTitle : custom
            if !status.isEmpty {
                if let url = statusURL(status) {
                    stack.addArrangedSubview(linkButton(status, url: url))
                } else {
                    stack.addArrangedSubview(detailLabel(status))
                }
            }

            var stats: [String] = []
            if let posts = profile.userMessageCount { stats.append(title("Посты: \(posts.formatted())", "Posts: \(posts.formatted())")) }
            if let reactions = profile.userReactionScore { stats.append(title("Реакции: \(reactions.formatted())", "Reactions: \(reactions.formatted())")) }
            if profile.userIsVerified == true { stats.append(title("Подтверждён", "Verified")) }
            if !stats.isEmpty { stack.addArrangedSubview(detailLabel(stats.joined(separator: "  ·  "))) }
            if let raw = profile.links?.permalink, let url = statusURL(raw) {
                stack.addArrangedSubview(linkButton(title("Открыть профиль", "Open profile"), url: url))
            }
        } else if loading {
            let indicator = UIActivityIndicatorView(style: .medium)
            indicator.startAnimating()
            stack.addArrangedSubview(indicator)
        } else if profileFailed {
            stack.addArrangedSubview(detailLabel(title("Не удалось загрузить профиль. Потяни вниз, чтобы повторить.", "Couldn’t load the profile. Pull down to retry.")))
        } else {
            stack.addArrangedSubview(detailLabel(title("Подключи аккаунт Lolz с помощью API-токена.", "Connect your Lolz account with an API token.")))
        }
        return cell
    }

    private func detailLabel(_ text: String) -> UILabel {
        let label = UILabel()
        label.text = text
        label.textColor = .secondaryLabel
        label.font = .preferredFont(forTextStyle: .subheadline)
        label.adjustsFontForContentSizeCategory = true
        label.textAlignment = .center
        label.numberOfLines = 0
        return label
    }

    private func statusURL(_ text: String) -> URL? {
        let value = text.hasPrefix("t.me/") ? "https://" + text : text
        guard !value.contains(where: { $0.isWhitespace }), let url = URL(string: value),
              url.scheme?.lowercased() == "https", let host = url.host, host.contains("."),
              url.user == nil, url.password == nil else { return nil }
        return url
    }

    private func linkButton(_ text: String, url: URL) -> UIButton {
        var config = UIButton.Configuration.plain()
        config.title = text
        config.titleLineBreakMode = .byCharWrapping
        config.image = UIImage(systemName: "arrow.up.right")
        config.imagePlacement = .trailing
        config.imagePadding = 6
        return UIButton(configuration: config, primaryAction: UIAction { _ in
            UIApplication.shared.open(url)
        })
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard indexPath.section == 1, !loading else { return }
        if indexPath.row == 0 {
            askForToken()
        } else if indexPath.row == 2 {
            do {
                try FermionLolzChats.disconnect()
                chatsFailure = nil
                profile = nil
                avatar = nil
                profileFailed = false
                tableView.reloadData()
            } catch {
                showError(error)
            }
        }
    }

    @objc private func toggleChats(_ sender: UISwitch) {
        if !sender.isOn {
            FermionLolzChats.setEnabled(false)
            return
        }
        guard !enablingChats, let token = FermionLolzToken.load(), scopes?.contains("conversate") != false else {
            sender.setOn(false, animated: true)
            return
        }
        enablingChats = true
        chatsFailure = nil
        tableView.reloadData()
        Task { [weak self] in
            defer {
                self?.enablingChats = false
                self?.tableView.reloadData()
            }
            do {
                _ = try await FermionLolzAPI(token: token).conversations()
                guard FermionLolzToken.load() == token else { return }
                FermionLolzChats.setEnabled(true)
            } catch {
                guard let self, FermionLolzToken.load() == token else { return }
                switch error {
                case FermionLolzAPI.Failure.access:
                    self.chatsFailure = self.title("Lolz отклонил доступ. Проверь право conversate.", "Lolz denied access. Check the conversate scope.")
                case FermionLolzAPI.Failure.response(404):
                    self.chatsFailure = self.title("Список бесед недоступен. Lolz API ответил 404.", "The conversation list is unavailable. Lolz API returned 404.")
                default:
                    self.chatsFailure = self.title("Не удалось проверить доступ. Попробуй ещё раз.", "Couldn’t check access. Try again.")
                }
            }
        }
    }

    private func askForToken() {
        let alert = UIAlertController(title: title("Токен Lolz", "Lolz token"), message: title("Для профиля нужен доступ read.", "The profile requires the read scope."), preferredStyle: .alert)
        alert.addTextField {
            $0.placeholder = "API token"
            $0.isSecureTextEntry = true
            $0.autocorrectionType = .no
            $0.autocapitalizationType = .none
        }
        alert.addAction(UIAlertAction(title: title("Отмена", "Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: title("Подключить", "Connect"), style: .default) { [weak self, weak alert] _ in
            guard let self, var token = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
            if token.lowercased().hasPrefix("bearer ") {
                token = String(token.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard !token.isEmpty, !token.contains(where: { $0.isWhitespace }) else { return }
            self.loadProfile(token: token, saveToken: true)
        })
        present(alert, animated: true)
    }

    @objc private func refresh() {
        guard let token = FermionLolzToken.load() else {
            refreshControl?.endRefreshing()
            return
        }
        loadProfile(token: token, saveToken: false)
    }

    private func loadProfile(token: String, saveToken: Bool) {
        guard !loading else { return }
        loading = true
        tableView.reloadData()
        Task { [weak self] in
            do {
                let profile = try await FermionLolzAPI(token: token).profile()
                guard let self else { return }
                if saveToken {
                    guard self.viewIfLoaded?.window != nil else { return }
                    try FermionLolzChats.save(token)
                    self.chatsFailure = nil
                }
                self.profile = profile
                self.avatar = nil
                self.profileFailed = false
                self.finishLoading()
                if let raw = profile.links?.avatarBig ?? profile.links?.avatar, let url = URL(string: raw),
                   let data = try? await FermionLolzAPI.avatarData(from: url),
                   FermionLolzToken.load() == token, (self.profile?.links?.avatarBig ?? self.profile?.links?.avatar) == raw {
                    self.avatar = UIImage(data: data)
                    self.tableView.reloadSections(IndexSet(integer: 0), with: .none)
                }
            } catch {
                guard let self else { return }
                self.profileFailed = self.profile == nil
                self.finishLoading()
                if saveToken { self.showError(error, profileOnly: true) }
            }
        }
    }

    private func finishLoading() {
        loading = false
        refreshControl?.endRefreshing()
        tableView.reloadData()
    }
}

private final class LolzInboxController: LolzTableController {
    private let api: FermionLolzAPI
    private var rows: [FermionLolzAPI.Conversation] = []
    private var page = 0
    private var more = true
    private var loading = false

    init(api: FermionLolzAPI, russian: Bool) {
        self.api = api
        super.init(russian: russian)
    }

    required init?(coder: NSCoder) { return nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = title("Чаты Lolz", "Lolz Chats")
        navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .close, target: self, action: #selector(close))
        navigationItem.rightBarButtonItem = UIBarButtonItem(image: UIImage(systemName: "gearshape"), style: .plain, target: self, action: #selector(openSettings))
        refreshControl = UIRefreshControl()
        refreshControl?.addTarget(self, action: #selector(refresh), for: .valueChanged)
        refresh()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !FermionLolzChats.isEnabled || !api.usesCurrentToken {
            dismiss(animated: animated)
        }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { rows.count }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let conversation = rows[indexPath.row]
        let subtitle = conversation.isUnread != 0 ? title("Непрочитанное", "Unread") : nil
        return row("conversation", text: conversation.title, subtitle: subtitle, accessory: .disclosureIndicator)
    }

    override func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        if indexPath.row == rows.count - 1 && more && !loading { fetch(page + 1) }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let controller = LolzConversationController(api: api, conversation: rows[indexPath.row], russian: russian)
        controller.onRead = { [weak self] in self?.refresh() }
        navigationController?.pushViewController(controller, animated: true)
    }

    @objc private func openSettings() {
        navigationController?.pushViewController(LolzSettingsController(russian: russian), animated: true)
    }

    @objc private func refresh() { fetch(1) }

    private func fetch(_ requestedPage: Int) {
        guard !loading, FermionLolzChats.isEnabled else { refreshControl?.endRefreshing(); return }
        loading = true
        Task { [weak self, api] in
            do {
                let result = try await api.conversations(page: requestedPage)
                guard let self else { return }
                self.loading = false
                self.refreshControl?.endRefreshing()
                if requestedPage == 1 { self.rows = [] }
                var existing = Set(self.rows.map(\.conversationId))
                self.rows.append(contentsOf: result.conversations.filter { existing.insert($0.conversationId).inserted })
                self.page = requestedPage
                self.more = result.links.hasMore && !result.conversations.isEmpty
                self.tableView.reloadData()
            } catch {
                self?.loading = false
                self?.refreshControl?.endRefreshing()
                self?.showError(error)
            }
        }
    }
}

private final class LolzConversationController: LolzTableController {
    var onRead: (() -> Void)?
    private let api: FermionLolzAPI
    private let conversation: FermionLolzAPI.Conversation
    private var messages: [FermionLolzAPI.Message] = []
    private var page = 0
    private var more = true
    private var loading = false
    private var sending = false
    private var draft = ""
    private var markedRead = false

    init(api: FermionLolzAPI, conversation: FermionLolzAPI.Conversation, russian: Bool) {
        self.api = api
        self.conversation = conversation
        super.init(russian: russian)
    }

    required init?(coder: NSCoder) { return nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = conversation.title
        if conversation.conversationIsOpen {
            if api.allowsPosting {
                navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .compose, target: self, action: #selector(compose))
            } else {
                navigationItem.rightBarButtonItem = UIBarButtonItem(image: UIImage(systemName: "info.circle"), style: .plain, target: self, action: #selector(explainReadOnly))
            }
        }
        refreshControl = UIRefreshControl()
        refreshControl?.addTarget(self, action: #selector(refresh), for: .valueChanged)
        refresh()
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { messages.count }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let message = messages[indexPath.row]
        let date = Date(timeIntervalSince1970: Double(message.messageCreateDate))
        let timestamp = DateFormatter.localizedString(from: date, dateStyle: .short, timeStyle: .short)
        let cell = row("message", text: "\(message.creatorUsername) · \(timestamp)", subtitle: message.messageBodyPlainText)
        cell.selectionStyle = .none
        return cell
    }

    override func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        if indexPath.row == messages.count - 1 && more && !loading { fetch(page + 1) }
    }

    @objc private func refresh() { fetch(1) }

    private func fetch(_ requestedPage: Int) {
        guard !loading else { refreshControl?.endRefreshing(); return }
        loading = true
        let id = conversation.conversationId
        Task { [weak self, api] in
            do {
                let result = try await api.messages(id: id, page: requestedPage)
                guard let self else { return }
                if requestedPage == 1 { self.messages = [] }
                self.merge(result.messages)
                self.page = requestedPage
                self.more = result.links.hasMore && !result.messages.isEmpty
                self.loading = false
                self.refreshControl?.endRefreshing()
                self.tableView.reloadData()
                if requestedPage == 1, self.conversation.isUnread != 0, !self.markedRead,
                   self.navigationController?.topViewController === self {
                    self.markedRead = true
                    do {
                        try await api.markRead(id: id)
                        self.onRead?()
                    } catch {
                        self.markedRead = false
                    }
                }
            } catch {
                self?.loading = false
                self?.refreshControl?.endRefreshing()
                self?.showError(error)
            }
        }
    }

    private func merge(_ incoming: [FermionLolzAPI.Message]) {
        var unique = Dictionary(uniqueKeysWithValues: messages.map { ($0.messageId, $0) })
        for message in incoming { unique[message.messageId] = message }
        messages = unique.values.sorted { $0.messageId > $1.messageId }
    }

    @objc private func explainReadOnly() {
        let alert = UIAlertController(title: title("Только чтение", "Read-only"),
                                      message: title("Чтобы отправлять сообщения, добавь право post к токену.",
                                                     "To send messages, add the post scope to your token."), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }

    @objc private func compose() {
        guard !sending else { return }
        let alert = UIAlertController(title: title("Сообщение Lolz", "Lolz message"), message: nil, preferredStyle: .alert)
        alert.addTextField { $0.text = self.draft }
        alert.addAction(UIAlertAction(title: title("Отмена", "Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: title("Отправить", "Send"), style: .default) { [weak self, weak alert] _ in
            guard let self, let text = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty else { return }
            self.send(text)
        })
        present(alert, animated: true)
    }

    private func send(_ text: String) {
        draft = text
        sending = true
        navigationItem.rightBarButtonItem?.isEnabled = false
        let id = conversation.conversationId
        Task { [weak self, api] in
            do {
                let message = try await api.send(id: id, text: text)
                guard let self else { return }
                self.draft = ""
                self.merge([message])
                self.tableView.reloadData()
                self.tableView.setContentOffset(.zero, animated: true)
            } catch { self?.showError(error) }
            self?.sending = false
            self?.navigationItem.rightBarButtonItem?.isEnabled = true
        }
    }
}
