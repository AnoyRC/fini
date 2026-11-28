import FiniCore
import Foundation
import SwiftData

/// Turns recurring rules into real ledger entries. This is what lets the app
/// "run by itself": salary, rent and subscriptions appear on their day.
///
/// It is safe to run any number of times. Each occurrence has the key
/// `ruleID|dayKey`; an occurrence whose key already exists — even on a deleted
/// entry — is never posted again.
@MainActor
struct RecurringPoster {
    let store: FiniStore

    /// Posts every occurrence that has come due up to `today`.
    /// Returns how many entries were created.
    @discardableResult
    func run(today: DayKey) -> Int {
        let rules = store.liveRules()
        guard !rules.isEmpty else { return 0 }

        var existingKeys = Set(postedKeys())
        var created = 0

        for rule in rules {
            defer { rule.postedThroughDayKey = max(rule.postedThroughDayKey ?? 0, today.value) }
            // Occurrences that fall while a rule is paused are skipped for good.
            guard !rule.isPaused else { continue }

            let recurrence = rule.recurrence
            let from = rule.postedThroughDayKey.map { DayKey($0).adding(days: 1) } ?? recurrence.start
            guard from <= today else { continue }

            for day in recurrence.occurrences(from: max(from, recurrence.start), through: today) {
                let key = BudgetEngine.occurrenceKey(rule.id, day)
                guard existingKeys.insert(key).inserted else { continue }
                store.addEntry(
                    EntryDraft(
                        kind: rule.kind,
                        amountMinor: rule.amountMinor,
                        day: day,
                        title: rule.title,
                        category: rule.category,
                        card: rule.card,
                        // A rule whose amount varies posts a guess to be confirmed.
                        isEstimate: rule.isVariable
                    ),
                    rule: rule,
                    occurrenceKey: key
                )
                created += 1
            }
        }

        store.save()
        return created
    }

    /// Keys of every occurrence ever posted, including soft-deleted ones.
    private func postedKeys() -> [String] {
        let descriptor = FetchDescriptor<LedgerEntry>(predicate: #Predicate { $0.occurrenceKey != nil })
        let entries = (try? store.context.fetch(descriptor)) ?? []
        return entries.compactMap(\.occurrenceKey)
    }
}
