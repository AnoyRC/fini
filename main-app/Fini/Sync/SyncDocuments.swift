import FiniCore
import Foundation

// What a row looks like on its way to and from fini's server. Each record is
// one whole row as JSON, keyed by the UUID the app already gives it.
//
// On the wire: camelCase names, UUIDs in lower case, and every stamp a whole
// number of milliseconds since 1970. Relationships travel as UUIDs and are
// turned back into object references on arrival. Split shares ride inside
// their entry; trip members are a list of IDs on the trip.

/// The kinds of row that sync, in the order they are applied: anything a
/// record points at arrives before it.
enum SyncCollection: String, Codable, CaseIterable, Sendable {
    case profile, category, persona, card, trip, rule, entry

    /// Where this collection comes in `allCases`.
    var applyOrder: Int { Self.allCases.firstIndex(of: self)! }
}

/// One record as it travels. `id`, `updatedAt` and `deletedAt` sit beside
/// `data` because the server needs them; `createdAt` is inside `data`.
struct SyncChange: Equatable, Sendable {
    var id: UUID
    var updatedAt: Int64
    var deletedAt: Int64?
    var data: SyncDocument

    var collection: SyncCollection { data.collection }
    var stamps: SyncStamps { SyncStamps(updatedAt: updatedAt, deletedAt: deletedAt) }
}

enum SyncDocument: Equatable, Sendable {
    case profile(ProfileDoc)
    case category(CategoryDoc)
    case persona(PersonaDoc)
    case card(CardDoc)
    case trip(TripDoc)
    case rule(RuleDoc)
    case entry(EntryDoc)
    /// A record deleted long enough ago that the server has removed what it
    /// said, keeping only its ID and stamps (see the server's retention.ts).
    /// It only ever arrives; this device never sends one.
    case cleared(SyncCollection)

    var collection: SyncCollection {
        switch self {
        case .cleared(let collection): collection
        case .profile: .profile
        case .category: .category
        case .persona: .persona
        case .card: .card
        case .trip: .trip
        case .rule: .rule
        case .entry: .entry
        }
    }
}

/// UUIDs go out in lower case, as the server and Postgres write them. Swift
/// prints them in upper case; compare them as `UUID`s, never as text.
enum WireID {
    static func string(_ id: UUID) -> String { id.uuidString.lowercased() }
    static func string(_ id: UUID?) -> String? { id.map(string) }
    static func uuid(_ text: String?) -> UUID? { text.flatMap(UUID.init(uuidString:)) }
}

struct ProfileDoc: Codable, Equatable, Sendable {
    var createdAt: Int64
    var displayName: String
    var currencyCode: String
    var openingBalanceMinor: Int
    var openingDayKey: Int
    var cycleStartDay: Int
    var onboardingDone: Bool
}

struct CategoryDoc: Codable, Equatable, Sendable {
    var createdAt: Int64
    var name: String
    var symbol: String
    var colorHex: String
    var kind: String
    var sortOrder: Int
    var isArchived: Bool
}

struct PersonaDoc: Codable, Equatable, Sendable {
    var createdAt: Int64
    var name: String
    var emoji: String
    var colorHex: String
    var isArchived: Bool
}

struct CardDoc: Codable, Equatable, Sendable {
    var createdAt: Int64
    var name: String
    var last4: String
    var limitMinor: Int?
    var billingDay: Int
    var dueDay: Int
    var openingOwedMinor: Int
    var openingStatementMinor: Int
    var openingDayKey: Int
    var colorHex: String
    var isArchived: Bool
}

struct TripDoc: Codable, Equatable, Sendable {
    var createdAt: Int64
    var name: String
    var emoji: String
    var startDayKey: Int
    var endDayKey: Int?
    var budgetMinor: Int?
    var currencyCode: String?
    var memberIds: [String]
}

struct RuleDoc: Codable, Equatable, Sendable {
    var createdAt: Int64
    var title: String
    var kind: String
    var amountMinor: Int
    var frequency: String
    var interval: Int
    var startDayKey: Int
    var endDayKey: Int?
    var categoryId: String?
    var cardId: String?
    var isPaused: Bool
    var postedThroughDayKey: Int?
    var isVariable: Bool
}

struct ShareDoc: Codable, Equatable, Sendable {
    /// Nil for the user's own share.
    var personaId: String?
    var amountMinor: Int
    var sortOrder: Int
}

struct EntryDoc: Codable, Equatable, Sendable {
    var createdAt: Int64
    var kind: String
    var amountMinor: Int
    var dayKey: Int
    var title: String
    var note: String
    var categoryId: String?
    var cardId: String?
    var tripId: String?
    var paidById: String?
    var counterpartyId: String?
    var direction: String?
    var ruleId: String?
    var occurrenceKey: String?
    var foreignAmountMinor: Int?
    var foreignCurrencyCode: String?
    var isEstimate: Bool
    var fromForex: Bool
    var forexBookMinor: Int?
    var shares: [ShareDoc]
}

// MARK: - JSON

extension SyncChange: Codable {
    private enum Keys: String, CodingKey {
        case collection, id, updatedAt, deletedAt, data
    }

    enum DecodingProblem: Error {
        case badID(String)
    }

    /// Reads whatever keys an object has, to tell an empty one apart.
    private struct AnyKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        let text = try container.decode(String.self, forKey: .id)
        guard let id = UUID(uuidString: text) else { throw DecodingProblem.badID(text) }
        self.id = id
        updatedAt = try container.decode(Int64.self, forKey: .updatedAt)
        deletedAt = try container.decodeIfPresent(Int64.self, forKey: .deletedAt)
        let collection = try container.decode(SyncCollection.self, forKey: .collection)
        if deletedAt != nil, try container.nestedContainer(keyedBy: AnyKey.self, forKey: .data).allKeys.isEmpty {
            data = .cleared(collection)
            return
        }
        switch collection {
        case .profile: data = .profile(try container.decode(ProfileDoc.self, forKey: .data))
        case .category: data = .category(try container.decode(CategoryDoc.self, forKey: .data))
        case .persona: data = .persona(try container.decode(PersonaDoc.self, forKey: .data))
        case .card: data = .card(try container.decode(CardDoc.self, forKey: .data))
        case .trip: data = .trip(try container.decode(TripDoc.self, forKey: .data))
        case .rule: data = .rule(try container.decode(RuleDoc.self, forKey: .data))
        case .entry: data = .entry(try container.decode(EntryDoc.self, forKey: .data))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: Keys.self)
        try container.encode(collection, forKey: .collection)
        try container.encode(WireID.string(id), forKey: .id)
        try container.encode(updatedAt, forKey: .updatedAt)
        // Always present, as null when the row is live: the server requires it.
        try container.encode(deletedAt, forKey: .deletedAt)
        switch data {
        case .profile(let doc): try container.encode(doc, forKey: .data)
        case .category(let doc): try container.encode(doc, forKey: .data)
        case .persona(let doc): try container.encode(doc, forKey: .data)
        case .card(let doc): try container.encode(doc, forKey: .data)
        case .trip(let doc): try container.encode(doc, forKey: .data)
        case .rule(let doc): try container.encode(doc, forKey: .data)
        case .entry(let doc): try container.encode(doc, forKey: .data)
        case .cleared: _ = container.nestedContainer(keyedBy: AnyKey.self, forKey: .data)
        }
    }
}

// MARK: - Model to document

private func ms(_ date: Date) -> Int64 { SyncStamp.millis(date) }

extension SyncedModel {
    fileprivate func change(_ data: SyncDocument) -> SyncChange {
        SyncChange(id: id, updatedAt: ms(updatedAt), deletedAt: deletedAt.map(ms), data: data)
    }
}

extension Profile {
    var syncChange: SyncChange {
        change(.profile(ProfileDoc(
            createdAt: ms(createdAt), displayName: displayName, currencyCode: currencyCode,
            openingBalanceMinor: openingBalanceMinor, openingDayKey: openingDayKey,
            cycleStartDay: cycleStartDay, onboardingDone: onboardingDone
        )))
    }
}

extension SpendCategory {
    var syncChange: SyncChange {
        change(.category(CategoryDoc(
            createdAt: ms(createdAt), name: name, symbol: symbol, colorHex: colorHex,
            kind: kindRaw, sortOrder: sortOrder, isArchived: isArchived
        )))
    }
}

extension Persona {
    var syncChange: SyncChange {
        change(.persona(PersonaDoc(
            createdAt: ms(createdAt), name: name, emoji: emoji, colorHex: colorHex, isArchived: isArchived
        )))
    }
}

extension CreditCard {
    var syncChange: SyncChange {
        change(.card(CardDoc(
            createdAt: ms(createdAt), name: name, last4: last4, limitMinor: limitMinor,
            billingDay: billingDay, dueDay: dueDay, openingOwedMinor: openingOwedMinor,
            openingStatementMinor: openingStatementMinor, openingDayKey: openingDayKey,
            colorHex: colorHex, isArchived: isArchived
        )))
    }
}

extension Trip {
    var syncChange: SyncChange {
        change(.trip(TripDoc(
            createdAt: ms(createdAt), name: name, emoji: emoji, startDayKey: startDayKey,
            endDayKey: endDayKey, budgetMinor: budgetMinor, currencyCode: currencyCode,
            // Deleted members stay listed, as they do on the device.
            memberIds: members.sorted { $0.createdAt < $1.createdAt }.map { WireID.string($0.id) }
        )))
    }
}

extension RecurringRule {
    var syncChange: SyncChange {
        change(.rule(RuleDoc(
            createdAt: ms(createdAt), title: title, kind: kindRaw, amountMinor: amountMinor,
            frequency: frequencyRaw, interval: interval, startDayKey: startDayKey, endDayKey: endDayKey,
            categoryId: WireID.string(category?.id), cardId: WireID.string(card?.id),
            isPaused: isPaused, postedThroughDayKey: postedThroughDayKey, isVariable: isVariable
        )))
    }
}

extension LedgerEntry {
    var syncChange: SyncChange {
        change(.entry(EntryDoc(
            createdAt: ms(createdAt), kind: kindRaw, amountMinor: amountMinor, dayKey: dayKey,
            title: title, note: note,
            categoryId: WireID.string(category?.id), cardId: WireID.string(card?.id),
            tripId: WireID.string(trip?.id), paidById: WireID.string(paidBy?.id),
            counterpartyId: WireID.string(counterparty?.id), direction: directionRaw,
            ruleId: WireID.string(recurringRule?.id), occurrenceKey: occurrenceKey,
            foreignAmountMinor: foreignAmountMinor, foreignCurrencyCode: foreignCurrencyCode,
            isEstimate: isEstimate, fromForex: fromForex, forexBookMinor: forexBookMinor,
            shares: liveShares.map {
                ShareDoc(
                    personaId: $0.isMine ? nil : WireID.string($0.persona?.id),
                    amountMinor: $0.amountMinor, sortOrder: $0.sortOrder
                )
            }
        )))
    }
}
