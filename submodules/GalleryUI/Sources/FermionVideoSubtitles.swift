import Foundation

struct FermionVideoSubtitles {
    private struct Cue {
        let start: Double
        let end: Double
        let text: String
    }

    private let cues: [Cue]
    private let latestEnd: [Double]

    init?(contentsOf url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard ["srt", "vtt"].contains(url.pathExtension.lowercased()),
              let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        guard let data = try? file.read(upToCount: 2 * 1024 * 1024 + 1) else { return nil }
        self.init(data: data)
    }

    init?(data: Data) {
        guard data.count <= 2 * 1024 * 1024 else { return nil }
        let utf16 = data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff])
        guard let text = String(data: data, encoding: utf16 ? .utf16 : .utf8) else { return nil }
        let lines = text.trimmingCharacters(in: CharacterSet(charactersIn: "\u{feff}"))
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        var blocks: [[String]] = [[]]
        for line in lines {
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                if blocks.last?.isEmpty == false { blocks.append([]) }
            } else {
                blocks[blocks.count - 1].append(line)
            }
        }
        let parsed: [Cue] = blocks.compactMap { block in
            guard let first = block.first, first != "WEBVTT", !first.hasPrefix("WEBVTT "), !first.hasPrefix("WEBVTT\t"),
                  first != "NOTE", !first.hasPrefix("NOTE "), !first.hasPrefix("NOTE\t"), first != "STYLE", first != "REGION",
                  let timingIndex = block.prefix(2).firstIndex(where: { $0.contains("-->") }) else { return nil }
            let bounds = block[timingIndex].components(separatedBy: "-->")
            guard bounds.count == 2, let start = Self.time(bounds[0]), let end = Self.time(bounds[1]), end > start else { return nil }
            let text = block.dropFirst(timingIndex + 1).joined(separator: "\n")
                .replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression)
                .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
                .replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&nbsp;", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            return Cue(start: start, end: end, text: String(text.prefix(1024)))
        }
        guard !parsed.isEmpty, parsed.count <= 20_000 else { return nil }
        let ordered = parsed.sorted { lhs, rhs in lhs.start == rhs.start ? lhs.end < rhs.end : lhs.start < rhs.start }
        var end: Double = 0
        self.cues = ordered
        self.latestEnd = ordered.map { cue in
            end = max(end, cue.end)
            return end
        }
    }

    func text(at timestamp: Double) -> String? {
        guard timestamp.isFinite else { return nil }
        var lower = 0
        var upper = self.cues.count
        while lower < upper {
            let mid = (lower + upper) / 2
            if self.cues[mid].start <= timestamp {
                lower = mid + 1
            } else {
                upper = mid
            }
        }
        var text: [String] = []
        var index = lower - 1
        while index >= 0, self.latestEnd[index] > timestamp, text.count < 4 {
            if self.cues[index].end > timestamp { text.append(self.cues[index].text) }
            index -= 1
        }
        return text.isEmpty ? nil : text.reversed().joined(separator: "\n")
    }

    private static func time(_ value: String) -> Double? {
        guard let raw = value.split(whereSeparator: \.isWhitespace).first else { return nil }
        let parts = raw.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3,
              let minutes = Int(parts[parts.count - 2]), (0 ..< 60).contains(minutes),
              let seconds = Double(parts.last!.replacingOccurrences(of: ",", with: ".")),
              seconds.isFinite, (0 ..< 60).contains(seconds) else { return nil }
        let hours = parts.count == 3 ? Int(parts[0]) : 0
        guard let hours, (0 ..< 10_000).contains(hours) else { return nil }
        return Double(hours * 3600 + minutes * 60) + seconds
    }
}
