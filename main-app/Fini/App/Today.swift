import FiniCore
import Foundation
import Observation

/// The single source of "today" for the whole app.
///
/// Everything date-dependent (the recurring poster, Home, every calculation)
/// reads the day from here, so a debug launch argument can pin it.
@MainActor
@Observable
final class Today {
    private(set) var key: DayKey
    private let pinned: DayKey?

    init() {
        let pinned = LaunchOptions.todayOverride.flatMap { DayKey(iso: $0) }
        self.pinned = pinned
        self.key = pinned ?? DayKey(date: .now)
    }

    /// A fixed day, for tests and previews.
    init(fixed: DayKey) {
        self.pinned = fixed
        self.key = fixed
    }

    /// Re-reads the clock. Returns true when the day changed.
    @discardableResult
    func refresh() -> Bool {
        let now = pinned ?? DayKey(date: .now)
        guard now != key else { return false }
        key = now
        return true
    }
}
