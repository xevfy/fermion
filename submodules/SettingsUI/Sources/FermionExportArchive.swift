import Foundation
import Postbox
import TelegramCore
import ZipArchive

enum FermionExportFormat {
    case html
    case json
    case archive(includeMedia: Bool)

    var includesMedia: Bool {
        if case let .archive(includeMedia) = self { return includeMedia }
        return false
    }
}

final class FermionExportOutput {
    let directory: URL
    let url: URL

    init(fileName: String) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Fermion-Export-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        self.directory = directory
        self.url = directory.appendingPathComponent(fileName)
    }

    deinit { try? FileManager.default.removeItem(at: directory) }
}

enum FermionExportArchive {
    static let maximumMediaBytes: Int64 = 512 * 1024 * 1024
    static let maximumMediaFiles = 1000

    enum ExportError: Error {
        case empty
        case cancelled
        case cannotArchive
    }

    struct Asset {
        let name: String
        let kind: String
        let path: String?
    }

    static func write(snapshot: FermionExportSnapshot, format: FermionExportFormat, title: String, russian: Bool,
                      titleForPeer: (EnginePeer) -> String, account: Bool,
                      resourcePath: (MediaResourceId) -> String?, isCancelled: () -> Bool) throws -> FermionExportOutput {
        guard let first = snapshot.chats.first else { throw ExportError.empty }
        try checkCancellation(isCancelled)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        switch format {
        case .html:
            let output = try FermionExportOutput(fileName: "messages.html")
            let document = html(chat: first, title: title, assets: [:], relativeRoot: "", formatter: formatter, russian: russian)
            try Data(document.utf8).write(to: output.url, options: .atomic)
            return output
        case .json:
            let output = try FermionExportOutput(fileName: "result.json")
            try writeJSON(json(chat: first, title: title, assets: [:], formatter: formatter), to: output.url)
            return output
        case let .archive(includeMedia):
            let output = try FermionExportOutput(fileName: account ? "Fermion-Chats.zip" : "Fermion-Chat.zip")
            let contentDirectory = output.directory.appendingPathComponent("contents", isDirectory: true)
            try FileManager.default.createDirectory(at: contentDirectory, withIntermediateDirectories: false)
            let media = includeMedia ? try collectMedia(snapshot: snapshot, directory: contentDirectory,
                resourcePath: resourcePath, isCancelled: isCancelled) : [:]

            var jsonChats: [[String: Any]] = []
            var links: [(title: String, path: String)] = []
            let chatDirectory = account ? contentDirectory.appendingPathComponent("chats", isDirectory: true) : contentDirectory
            if account { try FileManager.default.createDirectory(at: chatDirectory, withIntermediateDirectories: false) }
            for (index, chat) in snapshot.chats.enumerated() {
                try checkCancellation(isCancelled)
                let chatTitle = account ? titleForPeer(chat.peer) : title
                let htmlName = account ? "chat-\(index + 1).html" : "messages.html"
                let document = html(chat: chat, title: chatTitle, assets: media, relativeRoot: account ? "../" : "",
                    formatter: formatter, russian: russian)
                try Data(document.utf8).write(to: chatDirectory.appendingPathComponent(htmlName), options: .atomic)
                if account { links.append((chatTitle, "chats/" + htmlName)) }
                jsonChats.append(json(chat: chat, title: chatTitle, assets: media, formatter: formatter))
            }
            if account {
                let linksHTML = links.map { "<p><a href=\"\($0.path)\">\(FermionExportMarkup.escape($0.title))</a></p>" }.joined(separator: "\n")
                let index = document(title: title, body: linksHTML, russian: russian)
                try Data(index.utf8).write(to: contentDirectory.appendingPathComponent("index.html"), options: .atomic)
            }
            var jsonRoot: [String: Any] = account ? ["chats": ["list": jsonChats]] : jsonChats[0]
            let entries = media.values.flatMap { $0 }
            var exportDetails: [String: Any] = [
                "source": "local_cache",
                "reached_limit": snapshot.reachedLimit,
                "cached_attachments_requested": includeMedia,
                "embedded_files": Set(entries.compactMap(\.path)).count,
                "unavailable_attachments": entries.count(where: { $0.path == nil })
            ]
            if let timestamps = snapshot.timestamps {
                exportDetails["from_unixtime"] = timestamps.lowerBound
                exportDetails["through_unixtime"] = timestamps.upperBound
            }
            jsonRoot["fermion"] = exportDetails
            try writeJSON(jsonRoot, to: contentDirectory.appendingPathComponent("result.json"))
            try checkCancellation(isCancelled)
            guard SSZipArchive.createZipFile(atPath: output.url.path, withContentsOfDirectory: contentDirectory.path,
                                             keepParentDirectory: false, compressionLevel: 0, password: nil,
                                             aes: false, progressHandler: nil) else {
                throw ExportError.cannotArchive
            }
            try checkCancellation(isCancelled)
            guard containsAllFiles(archive: output.url, contents: contentDirectory) else { throw ExportError.cannotArchive }
            try FileManager.default.removeItem(at: contentDirectory)
            return output
        }
    }

    private static func containsAllFiles(archive: URL, contents: URL) -> Bool {
        let manager = FileManager.default
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        guard let entries = SSZipArchive.getEntriesForFile(atPath: archive.path),
              let files = manager.enumerator(at: contents, includingPropertiesForKeys: keys) else { return false }

        var sizes: [String: Int] = [:]
        for entry in entries {
            guard let size = Int(exactly: entry.uncompressedSize), sizes.updateValue(size, forKey: entry.path) == nil else { return false }
        }
        let prefixLength = contents.path.count + 1
        var expectedBytes: Int64 = 0
        for case let file as URL in files {
            guard let values = try? file.resourceValues(forKeys: Set(keys)) else { return false }
            guard values.isRegularFile == true else { continue }
            let relative = String(file.path.dropFirst(prefixLength))
            guard let size = values.fileSize, sizes.removeValue(forKey: relative) == size else { return false }
            expectedBytes += Int64(size)
        }
        guard sizes.values.allSatisfy({ $0 == 0 }),
              let archiveSize = try? archive.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return false }
        return Int64(archiveSize) > expectedBytes
    }

    private static func checkCancellation(_ isCancelled: () -> Bool) throws {
        if isCancelled() { throw ExportError.cancelled }
    }

    private static func collectMedia(snapshot: FermionExportSnapshot, directory: URL,
                                     resourcePath: (MediaResourceId) -> String?, isCancelled: () -> Bool) throws -> [MessageId: [Asset]] {
        let manager = FileManager.default
        let mediaDirectory = directory.appendingPathComponent("media", isDirectory: true)
        var assets: [MessageId: [Asset]] = [:]
        var copies: [MediaResourceId: String] = [:]
        var bytesRemaining = maximumMediaBytes
        for chat in snapshot.chats {
            for message in chat.messages.reversed() where !message.attachments.isEmpty {
                try checkCancellation(isCancelled)
                assets[message.id] = message.attachments.map { attachment in
                    var exportedPath: String?
                    for resource in attachment.resources {
                        if let previous = copies[resource] {
                            exportedPath = previous
                            break
                        }
                        guard copies.count < maximumMediaFiles, bytesRemaining > 0, !isCancelled(), let path = resourcePath(resource) else { continue }
                        let source = URL(fileURLWithPath: path)
                        guard let values = try? source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                              values.isRegularFile == true, values.isSymbolicLink != true, let size = values.fileSize,
                              size > 0, Int64(size) <= bytesRemaining else { continue }
                        if copies.isEmpty {
                            guard (try? manager.createDirectory(at: mediaDirectory, withIntermediateDirectories: true)) != nil else { break }
                        }
                        let fileName = "\(copies.count + 1)." + attachment.fileExtension
                        let destination = mediaDirectory.appendingPathComponent(fileName)
                        do {
                            do {
                                try manager.linkItem(at: source, to: destination)
                            } catch {
                                try manager.copyItem(at: source, to: destination)
                            }
                            bytesRemaining -= Int64(size)
                            let entry = "media/" + fileName
                            copies[resource] = entry
                            exportedPath = entry
                            break
                        } catch {
                            try? manager.removeItem(at: destination)
                        }
                    }
                    return Asset(name: attachment.name, kind: attachment.kind, path: exportedPath)
                }
            }
        }
        return assets
    }

    private static func writeJSON(_ object: [String: Any], to url: URL) throws {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(to: url, options: .atomic)
    }

    private static func json(chat: FermionExportChat, title: String, assets: [MessageId: [Asset]],
                             formatter: ISO8601DateFormatter) -> [String: Any] {
        let type: String
        switch chat.peer {
        case .user: type = "personal_chat"
        case .legacyGroup: type = "private_group"
        case let .channel(channel):
            if case .broadcast = channel.info {
                type = channel.addressName == nil ? "private_channel" : "public_channel"
            } else {
                type = channel.addressName == nil ? "private_supergroup" : "public_supergroup"
            }
        default: type = "personal_chat"
        }
        let rows: [[String: Any]] = chat.messages.map { message in
            let time = message.revision.messageDate
            let markup = FermionExportMarkup.desktop(text: message.text, entities: message.entities)
            var row: [String: Any] = [
                "id": message.id.id, "type": "message",
                "date": formatter.string(from: Date(timeIntervalSince1970: Double(time))),
                "date_unixtime": String(time), "text": markup.text, "text_entities": markup.entities
            ]
            if let author = message.revision.author { row["from"] = author }
            if let sender = message.peerId {
                let prefix = sender.namespace == Namespaces.Peer.CloudChannel ? "channel" : "user"
                row["from_id"] = prefix + String(sender.id._internalGetInt64Value())
            }
            if let entries = assets[message.id] {
                row["attachments"] = entries.map { asset -> [String: String] in
                    var entry = ["type": asset.kind, "name": asset.name]
                    if let path = asset.path { entry["path"] = path }
                    return entry
                }
                row["photo"] = entries.first(where: { $0.kind == "photo" && $0.path != nil })?.path
                row["file"] = entries.first(where: { $0.kind != "photo" && $0.path != nil })?.path
            }
            return row
        }
        return ["name": title, "type": type, "id": chat.peer.id.id._internalGetInt64Value(), "messages": rows]
    }

    private static func html(chat: FermionExportChat, title: String, assets: [MessageId: [Asset]], relativeRoot: String,
                             formatter: ISO8601DateFormatter, russian: Bool) -> String {
        var body = ""
        for message in chat.messages {
            let author = FermionExportMarkup.escape(message.revision.author ?? title)
            let timestamp = formatter.string(from: Date(timeIntervalSince1970: Double(message.revision.messageDate)))
            let text = FermionExportMarkup.html(text: message.text, entities: message.entities)
            body += "<article><header><strong>\(author)</strong><time>\(timestamp)</time></header><p dir=\"auto\">\(text)</p>"
            if let entries = assets[message.id] {
                body += "<ul>"
                for entry in entries {
                    let name = FermionExportMarkup.escape(entry.name)
                    if let path = entry.path {
                        body += "<li><a href=\"\(relativeRoot)\(path)\">\(name)</a></li>"
                    } else {
                        let description = russian ? "файл недоступен" : "file unavailable"
                        body += "<li>\(name) <small>(\(description))</small></li>"
                    }
                }
                body += "</ul>"
            }
            body += "</article>\n"
        }
        return document(title: title, body: body, russian: russian)
    }

    private static func document(title: String, body: String, russian: Bool) -> String {
        let name = FermionExportMarkup.escape(title)
        return """
        <!doctype html><html lang="\(russian ? "ru" : "en")"><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
        <title>\(name)</title><style>
        :root { color-scheme: light dark; }
        body { font: 16px -apple-system, system-ui; max-width: 46rem; margin: 2rem auto; padding: 0 1rem; }
        article { border-top: 1px solid #8886; padding: 1rem 0; overflow-wrap: anywhere; }
        header { display: flex; justify-content: space-between; gap: 1rem; font-size: .9rem; }
        time, small { opacity: .75; } p { white-space: pre-wrap; margin: .5rem 0 0; }
        </style><main><h1>\(name)</h1>
        \(body)
        </main></html>
        """
    }
}
