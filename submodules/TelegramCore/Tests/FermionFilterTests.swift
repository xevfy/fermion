import Foundation
import XCTest
@testable import TelegramCore

final class FermionFilterTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite: String!
    private var settings: FermionSettings!
    private var engine: FermionFilterEngine!
    override func setUp() {
        super.setUp()
        suite = "FermionFilterTests." + UUID().uuidString
        defaults = UserDefaults(suiteName: suite)!
        settings = FermionSettings(defaults: defaults)
        engine = FermionFilterEngine(settings: settings)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        engine = nil
        settings = nil
        defaults = nil
        super.tearDown()
    }

    func testObserversSeeUpdatedRules() {
        var snapshots: [Bool] = []
        let subscription = engine.changes.start(next: { _ in snapshots.append(self.engine.hasRules) })
        defer { subscription.dispose() }
        var rule = FermionFilterRule()
        rule.pattern = "spam"
        XCTAssertTrue(engine.save([rule]))
        settings.set(.filtersEnabled, true)
        XCTAssertEqual(snapshots.last, true)
        XCTAssertTrue(engine.save([]))
        XCTAssertEqual(snapshots.last, false)
    }

    func testSwitchAndStorage() {
        var rule = FermionFilterRule()
        rule.pattern = "#реклама"
        XCTAssertTrue(engine.save([rule]))
        XCTAssertFalse(engine.hasRules)
        settings.set(.filtersEnabled, true)
        XCTAssertTrue(engine.hides(text: "☀️ #Реклама", buttons: "", scope: .channel, peerId: 13, media: false))
        let restored = FermionFilterEngine(settings: FermionSettings(defaults: defaults))
        XCTAssertEqual(restored.rules, [rule])
        XCTAssertTrue(restored.hasRules)
        rule.enabled = false
        XCTAssertTrue(engine.save([rule]))
        XCTAssertFalse(engine.hasRules)
    }

    func testRegexScopeMediaAndButtons() {
        settings.set(.filtersEnabled, true)
        var rule = FermionFilterRule()
        rule.scope = .channel
        rule.peerId = "42"
        rule.pattern = #"купить\s+\d+"#
        rule.isRegex = true
        rule.kind = .media
        XCTAssertTrue(engine.save([rule]))
        func check(_ scope: FermionFilterRule.Scope, _ id: Int64, _ media: Bool) -> Bool {
            engine.hides(text: "Фото", buttons: "Купить 20", scope: scope, peerId: id, media: media)
        }
        XCTAssertFalse(check(.channel, 42, true))
        rule.matchButtons = true
        XCTAssertTrue(engine.save([rule]))
        XCTAssertTrue(check(.channel, 42, true))
        XCTAssertFalse(check(.user, 42, true))
        XCTAssertFalse(check(.channel, 43, true))
        XCTAssertFalse(check(.channel, 42, false))
    }

    func testAllowRulesAndVeto() {
        settings.set(.filtersEnabled, true)
        let rules = ["swift", "mac", "spam"].map { pattern -> FermionFilterRule in
            var rule = FermionFilterRule()
            rule.pattern = pattern
            rule.reversed = pattern != "spam"
            return rule
        }
        XCTAssertTrue(engine.save(rules))
        func hidden(_ text: String) -> Bool {
            engine.hides(text: text, buttons: "", scope: .group, peerId: 1, media: false)
        }
        XCTAssertTrue(hidden("linux"))
        XCTAssertFalse(hidden("Swift"))
        XCTAssertFalse(hidden("mac"))
        XCTAssertTrue(hidden("spam mac"))
        settings.set(.filtersEnabled, false)
        XCTAssertFalse(hidden("linux"))
    }

    func testInvalidImportDoesNotReplaceRules() {
        var rule = FermionFilterRule()
        rule.pattern = "hello"
        XCTAssertTrue(engine.save([rule]))
        XCTAssertFalse(engine.save([rule, rule]))
        XCTAssertNil(FermionFilterEngine.decode("not JSON"))
        var invalid = FermionFilterRule()
        invalid.pattern = "("
        invalid.isRegex = true
        XCTAssertFalse(engine.save([invalid]))
        invalid.pattern = "x"
        invalid.scope = .channel
        XCTAssertFalse(engine.save([invalid]))
        XCTAssertEqual(engine.rules, [rule])
    }

    func testDelayIsOptInAndDependsOnHiddenStatus() {
        settings.set(.ghostMode, true)
        XCTAssertFalse(settings.delayOutgoingText)
        settings.set(.ghostStealthSend, true)
        XCTAssertTrue(settings.delayOutgoingText)
        settings.set(.ghostDontSendOnline, false)
        XCTAssertFalse(settings.delayOutgoingText)
        settings.set(.ghostMode, false)
        settings.set(.ghostDontSendOnline, true)
        XCTAssertFalse(settings.delayOutgoingText)
    }
}
