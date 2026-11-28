import FiniCore
import Foundation
import UserNotifications

/// One local notification to schedule, as plain data.
struct PlannedNotification: Sendable, Equatable {
    var id: String
    var title: String
    var body: String
    /// The day to fire on; `nil` means every day.
    var day: DayKey?
    var hour: Int
    var minute: Int
}

/// What a card looks like to the planner.
struct CardReminderInput {
    var id: UUID
    var name: String
    var status: CardStatus
}

/// Works out which notifications should exist. Pure, so it can be tested.
enum NotificationPlanner {
    static let prefix = "fini."
    /// Days before the due date to send the early reminder.
    static let earlyWarningDays = 3
    static let cardHour = 9

    static func plan(
        cards: [CardReminderInput],
        today: DayKey,
        currencyCode: String,
        cardAlerts: Bool,
        dailyReminder: Bool,
        dailyReminderMinutes: Int
    ) -> [PlannedNotification] {
        var plans: [PlannedNotification] = []

        if cardAlerts {
            for card in cards {
                let status = card.status
                let owed = Money.format(minor: max(status.owed, 0), currencyCode: currencyCode)
                // A new billing cycle starts: the bill for the cycle just ended is ready.
                plans.append(PlannedNotification(
                    id: "\(prefix)card.\(card.id.uuidString).cycle",
                    title: "\(card.name): new billing cycle",
                    body: status.owed > 0
                        ? "Your bill is ready. You owe \(owed) on this card."
                        : "A new billing cycle starts today.",
                    day: status.nextCycleStart, hour: cardHour, minute: 0
                ))

                guard status.remainingToPay > 0 else { continue }
                let remaining = Money.format(minor: status.remainingToPay, currencyCode: currencyCode)
                let early = status.dueDate.adding(days: -earlyWarningDays)
                if early > today {
                    plans.append(PlannedNotification(
                        id: "\(prefix)card.\(card.id.uuidString).soon",
                        title: "\(card.name) bill due in \(earlyWarningDays) days",
                        body: "\(remaining) is still to pay by \(status.dueDate.shortDate).",
                        day: early, hour: cardHour, minute: 0
                    ))
                }
                if status.dueDate > today {
                    plans.append(PlannedNotification(
                        id: "\(prefix)card.\(card.id.uuidString).due",
                        title: "\(card.name) bill due today",
                        body: "\(remaining) is still to pay.",
                        day: status.dueDate, hour: cardHour, minute: 0
                    ))
                }
            }
        }

        if dailyReminder {
            let minutes = min(max(dailyReminderMinutes, 0), 24 * 60 - 1)
            plans.append(PlannedNotification(
                id: "\(prefix)daily",
                title: "What did you spend today?",
                body: "Log today's spending to keep your month on track.",
                day: nil, hour: minutes / 60, minute: minutes % 60
            ))
        }

        return plans
    }
}

/// Keeps the scheduled local notifications in step with the data.
/// Call `refresh` on launch and after anything that changes a card.
@MainActor
final class NotificationScheduler {
    static let shared = NotificationScheduler()

    enum Keys {
        static let cardAlerts = "notifyCards"
        static let dailyReminder = "notifyDaily"
        static let dailyReminderMinutes = "dailyReminderMinutes"
    }

    private init() {
        UserDefaults.standard.register(defaults: [
            Keys.cardAlerts: true,
            Keys.dailyReminder: false,
            Keys.dailyReminderMinutes: 21 * 60,
        ])
    }

    func refresh(store: FiniStore, today: DayKey) {
        let defaults = UserDefaults.standard
        let entries = store.liveEntries()
        let cards = store.liveCards().map {
            CardReminderInput(id: $0.id, name: $0.name, status: Calc.cardStatus($0, entries: entries, today: today))
        }
        let plans = NotificationPlanner.plan(
            cards: cards,
            today: today,
            currencyCode: store.existingProfile()?.currencyCode ?? "USD",
            cardAlerts: defaults.bool(forKey: Keys.cardAlerts),
            dailyReminder: defaults.bool(forKey: Keys.dailyReminder),
            dailyReminderMinutes: defaults.integer(forKey: Keys.dailyReminderMinutes)
        )
        Task { await NotificationScheduler.apply(plans) }
    }

    /// Asks for permission if it hasn't been decided yet. Returns whether
    /// notifications are allowed.
    nonisolated static func requestPermission() async -> Bool {
        let center = UNUserNotificationCenter.current()
        let status = await center.notificationSettings().authorizationStatus
        switch status {
        case .authorized, .provisional, .ephemeral:
            return true
        case .denied:
            return false
        case .notDetermined:
            return (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        @unknown default:
            return false
        }
    }

    /// Whether the user has turned notifications off for fini in system settings.
    nonisolated static func isDenied() async -> Bool {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
    }

    /// Replaces every pending fini notification with `plans`.
    nonisolated static func apply(_ plans: [PlannedNotification]) async {
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests().map(\.identifier)
        center.removePendingNotificationRequests(
            withIdentifiers: pending.filter { $0.hasPrefix(NotificationPlanner.prefix) }
        )

        let status = await center.notificationSettings().authorizationStatus
        guard status == .authorized || status == .provisional else { return }

        for plan in plans {
            let content = UNMutableNotificationContent()
            content.title = plan.title
            content.body = plan.body
            content.sound = .default

            var components = DateComponents()
            components.hour = plan.hour
            components.minute = plan.minute
            if let day = plan.day {
                components.year = day.year
                components.month = day.month
                components.day = day.day
            }
            let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: plan.day == nil)
            try? await center.add(UNNotificationRequest(identifier: plan.id, content: content, trigger: trigger))
        }
    }
}
