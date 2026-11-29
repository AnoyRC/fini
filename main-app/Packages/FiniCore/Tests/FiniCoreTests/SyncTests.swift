import Foundation
import Testing
@testable import FiniCore

/// The merge cases shared with the server's tests.
private struct MergeCases: Decodable {
    struct Case: Decodable, CustomTestStringConvertible {
        let name: String
        let server: SyncStamps?
        let device: SyncStamps
        let winner: String

        var testDescription: String { name }
    }

    let cases: [Case]

    static func load() throws -> [Case] {
        let url = try #require(Bundle.module.url(forResource: "sync-merge-cases", withExtension: "json", subdirectory: "Fixtures"))
        return try JSONDecoder().decode(MergeCases.self, from: Data(contentsOf: url)).cases
    }
}

@Suite struct SyncMergeTests {
    @Test func theSharedCasesAreThere() throws {
        #expect(try MergeCases.load().count >= 8)
    }

    @Test(arguments: try MergeCases.load())
    fileprivate func sharedCase(_ testCase: MergeCases.Case) {
        let winner = SyncMerge.deviceWins(server: testCase.server, device: testCase.device) ? "device" : "server"
        #expect(winner == testCase.winner)
    }
}

@Suite struct SyncStampTests {
    @Test func roundTripsWholeMilliseconds() {
        for millis: Int64 in [0, 1, 1_000, 1_764_400_000_123, 1_893_456_000_999] {
            #expect(SyncStamp.millis(SyncStamp.date(millis)) == millis)
        }
        let now = Date()
        #expect(SyncStamp.millis(SyncStamp.rounded(now)) == SyncStamp.millis(now))
    }

    @Test func onlyMovesForward() {
        let now = SyncStamp.date(1_764_400_000_000)
        // An older stamp: the edit gets "now".
        #expect(SyncStamp.millis(SyncStamp.next(after: SyncStamp.date(1_764_399_000_000), now: now)) == 1_764_400_000_000)
        // A stamp from a fast clock, ahead of now: the edit lands just past it.
        #expect(SyncStamp.millis(SyncStamp.next(after: SyncStamp.date(1_764_400_300_000), now: now)) == 1_764_400_300_001)
        // The same millisecond as now still moves forward.
        #expect(SyncStamp.millis(SyncStamp.next(after: now, now: now)) == 1_764_400_000_001)
        // A row the app made by itself, at stamp 0, gets a real stamp.
        #expect(SyncStamp.millis(SyncStamp.next(after: SyncStamp.floor, now: now)) == 1_764_400_000_000)
    }
}

@Suite struct DerivedIDTests {
    // Computed with Python's uuid.uuid5; see handover.md section 6.4.
    @Test func matchesTheVectors() {
        #expect(DerivedID.profile == UUID(uuidString: "ec4a7274-f757-5da2-87e8-02b3dc714651"))
        #expect(DerivedID.category(kind: .expense, name: "Food") == UUID(uuidString: "27455807-aad2-5902-b2f6-5ab54a34c36d"))
        #expect(DerivedID.category(kind: .income, name: "Salary") == UUID(uuidString: "4ec2b5ca-c2d9-5077-a95f-566e36131c95"))
        #expect(
            DerivedID.occurrence("3F2504E0-4F89-11D3-9A0C-0305E82C3301|20261201")
                == UUID(uuidString: "e8d92141-7c6b-55f2-b84a-92f1a728e650")
        )
    }

    @Test func occurrenceKeysFromTheEngineGiveTheSameID() {
        let rule = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!
        let key = BudgetEngine.occurrenceKey(rule, DayKey(20_261_201))
        #expect(DerivedID.occurrence(key) == UUID(uuidString: "e8d92141-7c6b-55f2-b84a-92f1a728e650"))
    }

    @Test func differentNamesGiveDifferentIDs() {
        #expect(DerivedID.category(kind: .expense, name: "Other") != DerivedID.category(kind: .income, name: "Other"))
    }
}
