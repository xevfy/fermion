import XCTest
@testable import SettingsUI

final class FermionSearchTests: XCTestCase {
    func testRussianAndEnglishQueriesResolveToTheSameSettingsPaths() {
        for russian in [true, false] {
            let items = fermionSearchableItems(russian: russian)
            let queries: [(String, [String])] = [
                ("fermion", ["Fermion", "фермион"]),
                ("fermion/privacy", ["peer id", "скрыть номер телефона", "Secret Chats"]),
                ("fermion/connection", ["parallel file transfers", "правила прокси"]),
                ("fermion/appearance", ["форма секций", "иконка приложения", "code font", "wider messages", "простые цитаты"]),
                ("fermion/navigation", ["счётчики папок", "скрыть архив", "чаты и папки", "folder counters", "hide archive", "Chats & Folders"]),
                ("fermion/chats", ["реклам", "hide ads", "стикеры", "звонки", "confirm actions", "preview recordings", "копирование и сохранение", "copy and save"]),
                ("fermion/message-menu", ["снимок сообщения", "действия в меню"]),
                ("fermion/media", ["ползунок зума", "кружки", "zoom slider", "ultra-wide camera", "фото с таймером", "timed videos", "ttl"]),
                ("fermion/tools", ["экспорт чатов", "export chats", "плагины"]),
                ("fermion/screenshots", ["обои чата", "chat wallpaper", "аватары в группах"]),
                ("fermion/integrations", ["интеграции", "Lolz"]),
                ("fermion/ghost", ["невидимка", "ghost", "статус в сети", "typing", "просмотры историй", "прочтение", "story views", "read receipts"]),
                ("fermion/filters", ["фильтры", "filters", "regex"]),
                ("fermion/history", ["история правок", "антиудаление", "удалённые", "edit history", "deleted messages"]),
                ("fermion/proxy-subscription", ["прокси-подписка", "proxy subscription", "SOCKS5", "HWID"])
            ]
            for (id, terms) in queries {
                for query in terms {
                    let results = searchSettingsItems(items: items, query: query).map { $0.id }
                    // Both the action and the data it exposes can match the same query.
                    switch query {
                    case "история правок", "edit history":
                        XCTAssertEqual(results, [AnyHashable(id), AnyHashable("fermion/message-menu")], query)
                    case "Fermion", "copy and save":
                        XCTAssertEqual(results.first, AnyHashable(id), query)
                    default:
                        XCTAssertEqual(results, [AnyHashable(id)], query)
                    }
                }
            }

            let itemsByID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
            XCTAssertNil(itemsByID["fermion/channel-feed"])
            XCTAssertEqual(itemsByID["fermion/history"]?.breadcrumbs, ["Fermion"])
            XCTAssertEqual(itemsByID["fermion/ghost"]?.breadcrumbs, ["Fermion", FermionMenuPage.privacy.title(russian: russian)])
            XCTAssertEqual(itemsByID["fermion/navigation"]?.breadcrumbs, ["Fermion"])
            XCTAssertEqual(itemsByID["fermion/filters"]?.breadcrumbs, ["Fermion", FermionMenuPage.tools.title(russian: russian)])
        }
    }

    func testEverySearchResultHasAUniqueLanguageIndependentTarget() {
        let russian = FermionMenuCatalog.entries(russian: true)
        let english = FermionMenuCatalog.entries(russian: false)
        XCTAssertEqual(russian.map { $0.row.id }, english.map { $0.row.id })
        XCTAssertEqual(Set(russian.map { $0.row.id }).count, russian.count)
        for entry in english {
            let hits = FermionMenuCatalog.search(entry.row.title, entries: russian, russian: true)
            XCTAssertTrue(hits.contains { $0.id == entry.row.id }, entry.row.title)
        }
        let targets = FermionMenuCatalog.search("удаленные сообщения", entries: english, russian: false)
        XCTAssertTrue(targets.contains { $0.id == "fermion.saveDeletedHistory" })
        let hidden = FermionMenuCatalog.search("on reply or reaction", entries: russian, russian: true)
        guard case let .result(page, id) = hidden.first?.destination else { return XCTFail("Missing hidden preference") }
        XCTAssertEqual(page, .ghost)
        XCTAssertEqual(id, "fermion.ghostReadOnInteract")
    }
}
