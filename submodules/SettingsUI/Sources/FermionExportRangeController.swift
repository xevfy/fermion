import AccountContext
import Display
import Foundation
import ItemListDatePickerItem
import ItemListUI
import PresentationDataUtils
import SwiftSignalKit
import TelegramPresentationData

private enum FermionExportDateField: Int, CaseIterable {
    case start
    case end
}

private struct FermionExportDateEntry: ItemListNodeEntry {
    let field: FermionExportDateField
    let title: String
    let format: PresentationDateTimeFormat
    let date: Int32
    let minimum: Int32
    let maximum: Int32
    let expandedDate: Bool
    let expandedTime: Bool
    let toggleDate: () -> Void
    let toggleTime: () -> Void
    let updated: (Int32) -> Void

    var stableId: Int { field.rawValue }
    var section: ItemListSectionId { 0 }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.field == rhs.field && lhs.title == rhs.title && lhs.format == rhs.format && lhs.date == rhs.date && lhs.minimum == rhs.minimum
            && lhs.maximum == rhs.maximum && lhs.expandedDate == rhs.expandedDate && lhs.expandedTime == rhs.expandedTime
    }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.stableId < rhs.stableId }

    func item(presentationData data: ItemListPresentationData, arguments: Any) -> ListViewItem {
        ItemListDatePickerItem(presentationData: data, systemStyle: .glass, dateTimeFormat: format, date: date,
            minDate: minimum, maxDate: maximum, title: title, displayingDateSelection: expandedDate, displayingTimeSelection: expandedTime,
            sectionId: section, style: .blocks, toggleDateSelection: toggleDate, toggleTimeSelection: toggleTime, updated: updated)
    }
}

private struct FermionExportDateSelection: Equatable {
    var start: Int32
    var end: Int32
    var expandedDate: FermionExportDateField? = .start
    var expandedTime: FermionExportDateField?

    subscript(field: FermionExportDateField) -> Int32 {
        switch field {
        case .start: return start
        case .end: return end
        }
    }

    var timestamps: ClosedRange<Int32> {
        let first = start - start % 60
        let last = Int32(clamping: Int64(end - end % 60) + 59)
        return first...last
    }
}

func fermionExportRangeController(context: AccountContext, completion: @escaping (ViewController, ClosedRange<Int32>) -> Void) -> ViewController {
    let calendar = Calendar.current
    let today = calendar.startOfDay(for: Date())
    let minimum: Int32 = 1_300_000_000
    let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) ?? today.addingTimeInterval(86_400)
    let maximum = Int32(clamping: Int64(tomorrow.timeIntervalSince1970))
    let start = calendar.date(byAdding: .day, value: -29, to: today) ?? today
    var selection = FermionExportDateSelection(start: max(minimum, Int32(clamping: Int64(start.timeIntervalSince1970))), end: maximum - 60)
    let values = ValuePromise(selection, ignoreRepeated: true)
    var choose: ((ClosedRange<Int32>) -> Void)?
    let signal = combineLatest(queue: .mainQueue(), context.sharedContext.presentationData, values.get())
    |> map { presentation, current -> (ItemListControllerState, (ItemListNodeState, Any)) in
        let russian = presentation.strings.baseLanguageCode == "ru"
        let data = ItemListPresentationData(presentation)
        let entries = FermionExportDateField.allCases.map { field in
            let title = field == .start ? (russian ? "С" : "From") : (russian ? "По" : "Through")
            return FermionExportDateEntry(field: field, title: title, format: presentation.dateTimeFormat,
                date: current[field], minimum: minimum, maximum: maximum, expandedDate: current.expandedDate == field,
                expandedTime: current.expandedTime == field, toggleDate: {
                    selection.expandedDate = selection.expandedDate == field ? nil : field
                    selection.expandedTime = nil
                    values.set(selection)
                }, toggleTime: {
                    selection.expandedTime = selection.expandedTime == field ? nil : field
                    selection.expandedDate = nil
                    values.set(selection)
                }, updated: { date in
                    switch field {
                    case .start:
                        selection.start = date
                        selection.end = max(selection.end, date)
                    case .end:
                        selection.end = date
                        selection.start = min(selection.start, date)
                    }
                    values.set(selection)
                })
        }
        let next = ItemListNavigationButton(content: .text(russian ? "Продолжить" : "Continue"), style: .bold,
            enabled: true, action: { choose?(selection.timestamps) })
        let view = ItemListControllerState(presentationData: data, title: .text(russian ? "Период экспорта" : "Export dates"),
            leftNavigationButton: nil, rightNavigationButton: next,
            backNavigationButton: ItemListBackButton(title: presentation.strings.Common_Back))
        return (view, (ItemListNodeState(presentationData: data, entries: entries, style: .blocks, animateChanges: false), ()))
    }
    let controller = ItemListController(context: context, state: signal)
    choose = { [weak controller] dates in
        guard let controller else { return }
        completion(controller, dates)
    }
    return controller
}
