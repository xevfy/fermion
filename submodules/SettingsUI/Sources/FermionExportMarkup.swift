import Foundation
import TelegramCore

enum FermionExportMarkup {
    private enum Style: Equatable {
        case tag(String, String)
        case link(String, String)

        var desktopType: String {
            switch self {
            case let .tag(_, type), let .link(_, type): return type
            }
        }

        func html(_ content: String) -> String {
            switch self {
            case let .tag(tag, _):
                return "<\(tag)>\(content)</\(tag)>"
            case let .link(url, _):
                let escapedURL = FermionExportMarkup.escape(url).replacingOccurrences(of: "\"", with: "&quot;")
                return "<a href=\"\(escapedURL)\" rel=\"noreferrer\">\(content)</a>"
            }
        }

        var isLink: Bool {
            if case .link = self { return true }
            return false
        }
    }

    private struct Segment {
        var text: String
        let styles: [Style]

        var html: String {
            styles.reversed().reduce(FermionExportMarkup.escape(text)) { content, style in
                style.html(content)
            }
        }

        var desktop: [String: String] {
            let style = styles.first(where: \.isLink) ?? styles.first
            var value = ["type": style?.desktopType ?? "plain", "text": text]
            if case let .link(url, "text_link") = style { value["href"] = url }
            return value
        }
    }

    static func html(text: String, entities: [MessageTextEntity]) -> String {
        segments(text: text, entities: entities).map(\.html).joined()
    }

    static func desktop(text: String, entities: [MessageTextEntity]) -> (text: Any, entities: [[String: String]]) {
        let segments = segments(text: text, entities: entities)
        let entries = segments.map(\.desktop)
        if segments.allSatisfy({ $0.styles.isEmpty }) { return (text, entries) }
        let mixed: [Any] = zip(segments, entries).map { segment, entry -> Any in
            return segment.styles.isEmpty ? segment.text : entry
        }
        return (mixed, entries)
    }

    static func escape(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func segments(text: String, entities: [MessageTextEntity]) -> [Segment] {
        guard !entities.isEmpty else { return [Segment(text: text, styles: [])] }
        let utf16 = Array(text.utf16)
        let length = utf16.count
        func isScalarBoundary(_ offset: Int) -> Bool {
            offset == length || !(0xDC00 ... 0xDFFF).contains(utf16[offset])
        }
        let ranges = entities.prefix(128).compactMap { entity -> (Range<Int>, Style)? in
            let range = entity.range
            guard range.lowerBound >= 0, range.upperBound <= length, !range.isEmpty,
                  isScalarBoundary(range.lowerBound), isScalarBoundary(range.upperBound) else { return nil }
            let value = String(decoding: utf16[range], as: UTF16.self)
            guard let style = self.style(entity.type, text: value) else { return nil }
            return (range, style)
        }
        guard !ranges.isEmpty else { return [Segment(text: text, styles: [])] }
        let points = Set(ranges.flatMap { [$0.0.lowerBound, $0.0.upperBound] } + [0, length]).sorted()
        var output: [Segment] = []
        for (start, end) in zip(points, points.dropFirst()) {
            var styles: [Style] = []
            for (range, style) in ranges where range.lowerBound <= start && end <= range.upperBound {
                if !styles.contains(style), !style.isLink || !styles.contains(where: \.isLink) {
                    styles.append(style)
                }
            }
            let part = String(decoding: utf16[start ..< end], as: UTF16.self)
            if output.last?.styles == styles {
                output[output.count - 1].text += part
            } else {
                output.append(Segment(text: part, styles: styles))
            }
        }
        return output
    }

    private static func style(_ type: MessageTextEntityType, text: String) -> Style? {
        switch type {
        case .Bold: return .tag("strong", "bold")
        case .Italic: return .tag("em", "italic")
        case .Code: return .tag("code", "code")
        case .Pre: return .tag("code", "pre")
        case .Strikethrough: return .tag("s", "strikethrough")
        case .Underline: return .tag("u", "underline")
        case let .TextUrl(url): return self.link(url, type: "text_link")
        case .Url:
            return self.link(text.contains("://") ? text : "https://" + text, type: "link")
        default: return nil
        }
    }

    private static func link(_ value: String, type: String) -> Style? {
        guard value.utf8.count <= 2_048,
              let url = URLComponents(string: value),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              url.host?.isEmpty == false, url.user == nil, url.password == nil,
              let absolute = url.url?.absoluteString else {
            return nil
        }
        return .link(absolute, type)
    }
}
