import Foundation
import SwiftSignalKit

public struct FermionFilterRule: Codable, Equatable {
    public enum Scope: String, Codable, CaseIterable { case all, user, group, channel }
    public enum Kind: String, Codable, CaseIterable { case any, text, media }
    public var id = UUID()
    public var pattern = ""
    public var isRegex = false
    public var scope: Scope = .all
    public var peerId = ""
    public var kind: Kind = .any
    public var reversed = false
    public var matchButtons = false
    public var enabled = true
    public init() {}

    public var isValid: Bool {
        guard !pattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              pattern.utf16.count <= 256, peerId.count <= 19,
              scope == .all || (Int64(peerId) ?? 0) > 0 else { return false }
        return !isRegex || (try? NSRegularExpression(pattern: pattern, options: .caseInsensitive)) != nil
    }
}

public extension FermionKey where Value == Bool {
    static let filtersEnabled = FermionKey("filtersEnabled", false)
}

public final class FermionFilterEngine {
    public static let rulesKey = FermionKey<String>("filters.v1", "[]")
    public static let shared = FermionFilterEngine(settings: .shared)
    public static let limit = 100
    public let settings: FermionSettings
    private let updates = ValuePromise<Bool>(true, ignoreRepeated: false)
    public var changes: Signal<Bool, NoError> { updates.get() }
    private let lock = NSLock()
    private var cache: [(FermionFilterRule, NSRegularExpression?)] = []
    private var subscription: Disposable?

    public init(settings: FermionSettings) {
        self.settings = settings
        subscription = combineLatest(settings.signal(.filtersEnabled), settings.signal(Self.rulesKey)).start(next: { [weak self] enabled, json in
            guard let self else { return }
            let rules = enabled ? Self.decode(json) ?? [] : []
            let compiled = rules.filter(\.enabled).map { rule in
                (rule, rule.isRegex ? try? NSRegularExpression(pattern: rule.pattern, options: .caseInsensitive) : nil)
            }
            self.lock.lock()
            self.cache = compiled
            self.lock.unlock()
            self.updates.set(true)
        })
    }

    deinit { subscription?.dispose() }

    public static func decode(_ json: String) -> [FermionFilterRule]? {
        guard json.utf8.count <= 262144,
              let rows = try? JSONDecoder().decode([FermionFilterRule].self, from: Data(json.utf8)),
              rows.count <= limit, Set(rows.map(\.id)).count == rows.count,
              rows.allSatisfy(\.isValid) else { return nil }
        return rows
    }

    public var rules: [FermionFilterRule] {
        Self.decode(settings.value(Self.rulesKey)) ?? []
    }

    @discardableResult public func save(_ rows: [FermionFilterRule]) -> Bool {
        guard let data = try? JSONEncoder().encode(rows), let json = String(data: data, encoding: .utf8), Self.decode(json) != nil else { return false }
        settings.set(Self.rulesKey, json)
        return true
    }

    public var hasRules: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !cache.isEmpty
    }

    // Ordinary rules veto a match. Allow-list rules for the same scope are alternatives.
    public func hides(text: String, buttons: @autoclosure () -> String, scope: FermionFilterRule.Scope, peerId: Int64, media: Bool) -> Bool {
        lock.lock()
        let rules = cache
        lock.unlock()
        var needsMatch = false
        var allowed = false
        var buttonText: String?
        let deadline = ProcessInfo.processInfo.systemUptime + 0.003
        for (rule, expression) in rules {
            guard rule.scope == .all || (rule.scope == scope && Int64(rule.peerId) == peerId),
                  rule.kind == .any || (media ? rule.kind == .media : rule.kind == .text) else { continue }
            var value = text
            if rule.matchButtons {
                if buttonText == nil { buttonText = buttons() }
                if let buttonText, !buttonText.isEmpty { value += "\n" + buttonText }
            }
            let matched: Bool
            if let expression {
                var found = false
                var timedOut = false
                expression.enumerateMatches(in: value, options: .reportProgress, range: NSRange(location: 0, length: value.utf16.count)) { result, flags, stop in
                    if result != nil {
                        found = true
                        stop.pointee = true
                    } else if flags.contains(.internalError) || ProcessInfo.processInfo.systemUptime >= deadline {
                        timedOut = true
                        stop.pointee = true
                    }
                }
                if timedOut { return false }
                matched = found
            } else {
                matched = value.range(of: rule.pattern, options: [.caseInsensitive, .literal]) != nil
            }
            if rule.reversed {
                needsMatch = true
                allowed = allowed || matched
            } else if matched {
                return true
            }
        }
        return needsMatch && !allowed
    }
}
