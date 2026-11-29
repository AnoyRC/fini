import FiniCore
import Foundation
import SwiftData
import Testing
@testable import Fini

/// Facts about SwiftData that sync is built on, checked on a real store file
/// with a fresh container for each reload. If an OS update changes one of
/// these, sync's assumptions need another look (handover.md, Milestone 0).
@MainActor
@Suite struct SwiftDataProbeTests {
    /// A store file in a new temporary folder.
    private func storeFile() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "fini-probe-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appending(path: "Fini.store")
    }

    private func container(at url: URL) throws -> ModelContainer {
        let configuration = ModelConfiguration("Fini", schema: Persistence.schema, url: url)
        return try ModelContainer(for: Persistence.schema, configurations: [configuration])
    }

    /// Inserting a second row with an `id` that already exists replaces the
    /// first: there is one row afterwards, holding the second one's values.
    /// So applying a synced record must always look the row up first.
    @Test func insertingADuplicateIDReplacesTheRow() throws {
        let url = try storeFile()
        let id = UUID()
        do {
            let context = ModelContext(try container(at: url))
            let first = Persona(name: "First", emoji: "", colorHex: "000000")
            first.id = id
            context.insert(first)
            try context.save()

            let second = Persona(name: "Second", emoji: "", colorHex: "111111")
            second.id = id
            context.insert(second)
            try context.save()
        }
        let reloaded = ModelContext(try container(at: url))
        let rows = try reloaded.fetch(FetchDescriptor<Persona>())
        #expect(rows.count == 1)
        #expect(rows.first?.name == "Second")
    }

    /// A row's `id` can be changed in place, and the entries and rules that
    /// point at it still do after a save and a reload. Sync relies on this to
    /// give an existing profile and default categories their derived IDs.
    @Test func changingAnIDInPlaceKeepsRelationships() throws {
        let url = try storeFile()
        let newID = UUID()
        let oldID: UUID
        do {
            let context = ModelContext(try container(at: url))
            let category = SpendCategory(name: "Food", symbol: "fork.knife", colorHex: "FF8A3D", kind: .expense, sortOrder: 0)
            context.insert(category)
            let entry = LedgerEntry(kind: .expense, amountMinor: 100, dayKey: 20_261_201, title: "Lunch")
            context.insert(entry)
            entry.category = category
            let rule = RecurringRule(
                title: "Groceries", kind: .expense, amountMinor: 500, frequency: .weekly, startDayKey: 20_261_201
            )
            context.insert(rule)
            rule.category = category
            try context.save()
            oldID = category.id

            category.id = newID
            try context.save()
        }
        let reloaded = ModelContext(try container(at: url))
        let categories = try reloaded.fetch(FetchDescriptor<SpendCategory>())
        #expect(categories.map(\.id) == [newID])
        #expect(!categories.map(\.id).contains(oldID))
        let entry = try #require(try reloaded.fetch(FetchDescriptor<LedgerEntry>()).first)
        #expect(entry.category?.id == newID)
        let rule = try #require(try reloaded.fetch(FetchDescriptor<RecurringRule>()).first)
        #expect(rule.category?.id == newID)
    }
}
