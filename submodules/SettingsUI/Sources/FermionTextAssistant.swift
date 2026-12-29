import AccountContext
import Display
import Foundation
import UIKit

private struct FermionTextAssistantConfiguration: Codable {
    let endpoint: URL
    let model: String
    let apiKey: String
    let temperature: Double
    let systemRole: String

    static func endpoint(_ value: String) -> URL? {
        guard value.utf8.count <= 2048, let components = URLComponents(string: value),
              components.scheme?.lowercased() == "https", let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil, components.query == nil, components.fragment == nil,
              components.path.hasSuffix("/chat/completions") else { return nil }
        return components.url
    }

    static let store = FermionDeviceSecret<Self>(service: "Fermion.TextAssistant")
}

private final class FermionTextAssistantTransport: NSObject, URLSessionTaskDelegate {
    struct Response: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable { let content: String? }
            let message: Message
        }
        let choices: [Choice]
    }

    enum Failure: Error {
        case invalidResponse
        case denied
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    @available(iOS 15.0, *)
    func complete(_ text: String, instruction: String, configuration: FermionTextAssistantConfiguration) async throws -> String {
        var request = URLRequest(url: configuration.endpoint, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer " + configuration.apiKey, forHTTPHeaderField: "Authorization")
        let role = [configuration.systemRole, instruction].filter { !$0.isEmpty }.joined(separator: "\n")
        let messages: [[String: String]] = [
            ["role": "system", "content": role],
            ["role": "user", "content": text]
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": configuration.model, "temperature": configuration.temperature, "messages": messages, "stream": false
        ])
        let settings = URLSessionConfiguration.ephemeral
        settings.httpCookieStorage = nil
        settings.urlCredentialStorage = nil
        settings.timeoutIntervalForResource = 35
        let session = URLSession(configuration: settings, delegate: self, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw Failure.invalidResponse }
        if [401, 403].contains(http.statusCode) { throw Failure.denied }
        guard http.statusCode == 200 else { throw Failure.invalidResponse }
        let limit = 256 * 1024
        var body = Data()
        for try await byte in bytes {
            guard body.count < limit else { throw Failure.invalidResponse }
            body.append(byte)
        }
        guard let output = try JSONDecoder().decode(Response.self, from: body).choices.first?.message.content?
            .trimmingCharacters(in: .whitespacesAndNewlines), !output.isEmpty else { throw Failure.invalidResponse }
        return String(output.prefix(12_000))
    }
}

@MainActor
public enum FermionTextAssistant {
    private static func alert(context: AccountContext, title: String, text: String, copy: Bool = false) {
        let controller = UIAlertController(title: title, message: text, preferredStyle: .alert)
        let presentation = context.sharedContext.currentPresentationData.with { $0 }
        if copy {
            controller.addAction(UIAlertAction(title: presentation.strings.Conversation_ContextMenuCopy, style: .default, handler: { _ in
                UIPasteboard.general.setItems([["public.utf8-plain-text": text]], options: [.localOnly: true])
            }))
        }
        controller.addAction(UIAlertAction(title: presentation.strings.Common_OK, style: .cancel))
        context.sharedContext.mainWindow?.presentNative(controller)
    }

    public static func configure(context: AccountContext) {
        let presentation = context.sharedContext.currentPresentationData.with { $0 }
        let russian = presentation.strings.baseLanguageCode == "ru"
        let account = String(context.account.peerId.toInt64())
        let current = FermionTextAssistantConfiguration.store.read(account)
        let title = russian ? "Текстовый помощник" : "Text assistant"
        let detail = russian ? "HTTPS-адрес /chat/completions и модель твоего сервера." : "Enter your server’s HTTPS /chat/completions URL and model."
        let form = UIAlertController(title: title, message: detail, preferredStyle: .alert)
        form.addTextField { field in
            field.placeholder = "https://example.com/v1/chat/completions"
            field.text = current?.endpoint.absoluteString
            field.keyboardType = .URL
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
        }
        form.addTextField { field in
            field.placeholder = russian ? "Модель" : "Model"
            field.text = current?.model
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
        }
        form.addTextField { field in
            field.placeholder = current == nil ? "API key" : (russian ? "API-ключ сохранён" : "API key saved")
            field.isSecureTextEntry = true
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
        }
        form.addTextField { field in
            field.placeholder = russian ? "Температура (0–2)" : "Temperature (0–2)"
            field.text = current.map { String($0.temperature) } ?? "0.3"
            field.keyboardType = .decimalPad
        }
        form.addTextField { field in
            field.placeholder = russian ? "Системная инструкция" : "System instruction"
            field.text = current?.systemRole
        }
        form.addAction(UIAlertAction(title: presentation.strings.Common_Cancel, style: .cancel))
        if current != nil {
            form.addAction(UIAlertAction(title: russian ? "Удалить настройки" : "Remove configuration", style: .destructive, handler: { [weak form] _ in
                if !FermionTextAssistantConfiguration.store.remove(account) {
                    fermionAfterAlert(form) {
                        alert(context: context, title: title, text: russian ? "Не удалось удалить настройки." : "Couldn’t remove the configuration.")
                    }
                }
            }))
        }
        form.addAction(UIAlertAction(title: russian ? "Сохранить" : "Save", style: .default, handler: { [weak form] _ in
            guard let fields = form?.textFields, fields.count == 5 else { return }
            let values = fields.map { ($0.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
            guard let endpoint = FermionTextAssistantConfiguration.endpoint(values[0]), !values[1].isEmpty,
                  values[1].utf8.count <= 160, values[4].utf8.count <= 4096,
                  let temperature = Double(values[3].replacingOccurrences(of: ",", with: ".")), (0 ... 2).contains(temperature) else {
                fermionAfterAlert(form) {
                    alert(context: context, title: title, text: russian ? "Проверь адрес, модель, температуру и системную инструкцию." : "Check the URL, model, temperature, and system instruction.")
                }
                return
            }
            let key = values[2].isEmpty && current?.endpoint == endpoint ? current?.apiKey ?? "" : values[2]
            guard !key.isEmpty, key.utf8.count <= 2048, !key.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
                fermionAfterAlert(form) {
                    alert(context: context, title: title, text: russian ? "Введи API-ключ для этого адреса." : "Enter the API key for this URL.")
                }
                return
            }
            let configuration = FermionTextAssistantConfiguration(endpoint: endpoint, model: values[1], apiKey: key, temperature: temperature, systemRole: values[4])
            if !FermionTextAssistantConfiguration.store.save(configuration, account: account) {
                fermionAfterAlert(form) {
                    alert(context: context, title: title, text: russian ? "Не удалось сохранить настройки." : "Couldn’t save the configuration.")
                }
            }
        }))
        context.sharedContext.mainWindow?.presentNative(form)
    }

    @available(iOS 15.0, *)
    public static func present(context: AccountContext, selectedText: String) {
        let presentation = context.sharedContext.currentPresentationData.with { $0 }
        let russian = presentation.strings.baseLanguageCode == "ru"
        let text = selectedText.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = russian ? "Текстовый помощник" : "Text assistant"
        guard !text.isEmpty, text.utf8.count <= 16_384 else {
            alert(context: context, title: title, text: russian ? "Выдели фрагмент покороче." : "Select a shorter excerpt.")
            return
        }
        guard let configuration = FermionTextAssistantConfiguration.store.read(String(context.account.peerId.toInt64())) else {
            configure(context: context)
            return
        }
        let language = Locale(identifier: "en").localizedString(forLanguageCode: presentation.strings.baseLanguageCode) ?? "English"
        let host = configuration.endpoint.host ?? ""
        let chooser = UIAlertController(title: title, message: russian ? "Выделенный текст будет отправлен на \(host)." : "The selected text will be sent to \(host).", preferredStyle: .alert)
        let options: [(String, String)] = [
            (russian ? "Перевести" : "Translate", "Translate the excerpt to \(language). Return only the translation."),
            (russian ? "Краткий пересказ" : "Summarize", "Summarize the excerpt in \(language). Keep it concise."),
            (russian ? "По системной инструкции" : "Run system instruction", "")
        ]
        for (name, instruction) in options where !instruction.isEmpty || !configuration.systemRole.isEmpty {
            chooser.addAction(UIAlertAction(title: name, style: .default, handler: { [weak chooser] _ in
                fermionAfterAlert(chooser) {
                    run(context: context, configuration: configuration, name: name, instruction: instruction, text: text)
                }
            }))
        }
        chooser.addAction(UIAlertAction(title: presentation.strings.Common_Cancel, style: .cancel))
        context.sharedContext.mainWindow?.presentNative(chooser)
    }

    @available(iOS 15.0, *)
    private static func run(context: AccountContext, configuration: FermionTextAssistantConfiguration, name: String, instruction: String, text: String) {
        let strings = context.sharedContext.currentPresentationData.with { $0.strings }
        let russian = strings.baseLanguageCode == "ru"
        let job = Task {
            try await FermionTextAssistantTransport().complete(text, instruction: instruction, configuration: configuration)
        }
        let progress = UIAlertController(title: name, message: russian ? "Ждём ответ сервера…" : "Waiting for the server…", preferredStyle: .alert)
        progress.addAction(UIAlertAction(title: strings.Common_Cancel, style: .cancel, handler: { _ in job.cancel() }))
        context.sharedContext.mainWindow?.presentNative(progress)
        Task { @MainActor [weak progress] in
            let result = await job.result
            guard let progress, !job.isCancelled else { return }
            fermionAfterAlert(progress) {
                switch result {
                case let .success(output):
                    alert(context: context, title: name, text: output, copy: true)
                case .failure(FermionTextAssistantTransport.Failure.denied):
                    alert(context: context, title: name, text: russian ? "Сервер отклонил API-ключ." : "The server rejected the API key.")
                case .failure:
                    alert(context: context, title: name, text: russian ? "Не удалось получить ответ от сервера." : "Couldn’t get a response from the server.")
                }
            }
        }
    }
}
