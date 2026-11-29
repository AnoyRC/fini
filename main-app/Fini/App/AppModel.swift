import FiniCore
import Observation
import SwiftUI

/// The areas of the app. On iPhone they live in the menu sheet; on iPad and
/// Mac they are the sidebar.
enum AppSection: String, Hashable, CaseIterable, Identifiable {
    case home, cards, people, trips, recurring, breakdown, settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: "Home"
        case .cards: "Cards"
        case .people: "People"
        case .trips: "Trips"
        case .recurring: "Recurring & income"
        case .breakdown: "Breakdown"
        case .settings: "Settings"
        }
    }

    var symbol: String {
        switch self {
        case .home: "house.fill"
        case .cards: "creditcard.fill"
        case .people: "person.2.fill"
        case .trips: "airplane"
        case .recurring: "repeat"
        case .breakdown: "chart.pie.fill"
        case .settings: "gearshape.fill"
        }
    }
}

/// What the entry editor opens with.
enum EntryEditorMode {
    case new(kind: EntryKind, day: DayKey, trip: Trip?)
    case edit(LedgerEntry)
}

enum AppSheet: Identifiable {
    case entry(EntryEditorMode)
    case hub
    /// Enter the real amount for one estimate.
    case confirm(LedgerEntry)
    /// The list of everything still to confirm.
    case pending
    /// Sync is waiting for the person to choose what to keep.
    case syncChoice

    var id: String {
        switch self {
        case .entry(.new): "entry-new"
        case .entry(.edit(let entry)): "entry-\(entry.id.uuidString)"
        case .hub: "hub"
        case .confirm(let entry): "confirm-\(entry.id.uuidString)"
        case .pending: "pending"
        case .syncChoice: "sync-choice"
        }
    }
}

/// Navigation and presentation state shared across the app.
@MainActor
@Observable
final class AppModel {
    /// The day Home is showing.
    var selectedDay: DayKey
    /// Sidebar selection on iPad and Mac.
    var section: AppSection? = .home
    var sheet: AppSheet?
    /// Navigation path inside the menu sheet on iPhone.
    var hubPath = NavigationPath()
    var showsCalendar = false
    var showsBreakdown = false
    /// True when the database could not be opened and data is in memory only.
    var storageIsTemporary = false

    init(today: DayKey) {
        self.selectedDay = today
    }

    /// Opens a section: pushes it in the menu sheet on iPhone, selects it in
    /// the sidebar elsewhere.
    func open(_ section: AppSection, compact: Bool) {
        showsBreakdown = false
        showsCalendar = false
        if compact {
            var path = NavigationPath()
            path.append(section)
            hubPath = path
            sheet = .hub
        } else {
            self.section = section
        }
    }

    func openHub() {
        hubPath = NavigationPath()
        sheet = .hub
    }

    func newEntry(kind: EntryKind = .expense, trip: Trip? = nil) {
        sheet = .entry(.new(kind: kind, day: selectedDay, trip: trip))
    }

    func edit(_ entry: LedgerEntry) {
        sheet = .entry(.edit(entry))
    }
}
