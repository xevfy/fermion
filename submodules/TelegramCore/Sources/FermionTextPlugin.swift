import Foundation

/// Versioned local text transformations. A plugin has no access to the app or operating system.
public struct FermionTextPlugin: Codable {
    public static let maximumFileBytes = 16_384
    public static let maximumInstalled = 12

    public struct Step: Codable {
        enum Operation: String, Codable {
            case trim, uppercase, lowercase, deduplicateLines, replace
        }

        let op: Operation
        let find: String?
        let with: String?
    }

    let version: Int
    public let id: String
    public let name: String
    let steps: [Step]

    public static func parse(_ data: Data) -> Self? {
        guard data.count <= maximumFileBytes, let plugin = try? JSONDecoder().decode(Self.self, from: data),
              plugin.version == 1, (1 ... 64).contains(plugin.id.utf8.count),
              plugin.id.utf8.allSatisfy({ (97 ... 122).contains($0) || (48 ... 57).contains($0) || $0 == 45 || $0 == 46 }),
              !plugin.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              plugin.name.utf8.count <= 100, !plugin.name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              (1 ... 8).contains(plugin.steps.count) else { return nil }
        for step in plugin.steps where step.op == .replace {
            guard let find = step.find, (1 ... 256).contains(find.utf8.count),
                  let replacement = step.with, replacement.utf8.count <= 256 else { return nil }
        }
        return plugin
    }

    public func run(_ input: String) -> String? {
        let maximumOutput = 24 * 1024
        guard input.utf8.count <= maximumOutput else { return nil }
        var result = input
        for step in steps {
            switch step.op {
            case .trim:
                result = result.trimmingCharacters(in: .whitespacesAndNewlines)
            case .uppercase:
                result = result.uppercased()
            case .lowercase:
                result = result.lowercased()
            case .deduplicateLines:
                var seen = Set<Substring>()
                result = result.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
                    .filter { seen.insert($0).inserted }.joined(separator: "\n")
            case .replace:
                guard let find = step.find, !find.isEmpty, let replacement = step.with else { return nil }
                var tail = result[...]
                var output = ""
                var size = 0
                while let range = tail.range(of: find, options: .literal) {
                    let prefix = tail[..<range.lowerBound]
                    size += prefix.utf8.count + replacement.utf8.count
                    guard size <= maximumOutput else { return nil }
                    output += prefix
                    output += replacement
                    tail = tail[range.upperBound...]
                }
                guard size + tail.utf8.count <= maximumOutput else { return nil }
                output += tail
                result = output
            }
            guard result.utf8.count <= maximumOutput else { return nil }
        }
        return result
    }
}
