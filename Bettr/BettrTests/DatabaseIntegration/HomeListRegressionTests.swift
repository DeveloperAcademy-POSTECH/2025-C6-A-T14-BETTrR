import Foundation
import GRDB
import XCTest
@testable import Bettr

@MainActor
final class HomeListRegressionTests: XCTestCase {
    func test_refreshScripts_whenScriptsExist_thenSortsByLastViewedAtDescending() async throws {
        let model = try makeModel()
        let oldest = try await saveScript(title: "Oldest", viewedAt: 100)
        let newest = try await saveScript(title: "Newest", viewedAt: 300)
        let middle = try await saveScript(title: "Middle", viewedAt: 200)

        await model.refresh()

        let scripts = try XCTUnwrap(model.scripts)
        XCTAssertEqual(scripts.map(\.id), [newest.id, middle.id, oldest.id])
    }

    func test_refreshScripts_whenDatabaseIsEmpty_thenPublishesSuccessfulEmptyList() async throws {
        let model = try makeModel()
        XCTAssertNil(model.scripts)

        await model.refresh()

        let scripts = try XCTUnwrap(model.scripts)
        XCTAssertTrue(scripts.isEmpty)
    }

    func test_refreshScripts_afterSuccessfulDeletion_thenRemovesDeletedScript() async throws {
        let model = try makeModel()
        let deleted = try await saveScript(title: "Deleted", viewedAt: 200)
        let remaining = try await saveScript(title: "Remaining", viewedAt: 100)
        await model.refresh()
        XCTAssertEqual(try XCTUnwrap(model.scripts).count, 2)

        await model.deleteScript(id: try XCTUnwrap(deleted.id))

        let scripts = try XCTUnwrap(model.scripts)
        XCTAssertEqual(scripts.map(\.id), [remaining.id])
    }

    func test_observeScripts_receivesDatabaseChanges_andStopsAfterCancellation() async throws {
        _ = try makeModel()
        let service = ScriptManagementService(scriptRepository: ScriptRepository(dbQueue: dbQueue))
        let initial = expectation(description: "initial empty list")
        let added = expectation(description: "insert observed")
        let cancelled = expectation(description: "no observation after cancellation")
        cancelled.isInverted = true
        var hasAdded = false
        let observation = service.observeScripts { scripts in
            if scripts.isEmpty { initial.fulfill() }
            if scripts.contains(where: { $0.title == "Added" }) {
                hasAdded = true
                added.fulfill()
            }
            if hasAdded && scripts.contains(where: { $0.title == "After cancellation" }) {
                cancelled.fulfill()
            }
        } onError: { error in
            XCTFail("Observation failed: \(error)")
        }
        await fulfillment(of: [initial], timeout: 2)
        _ = try await saveScript(title: "Added", viewedAt: 1)
        await fulfillment(of: [added], timeout: 2)
        observation.cancel()
        _ = try await saveScript(title: "After cancellation", viewedAt: 2)
        await fulfillment(of: [cancelled], timeout: 0.2)
    }

    func test_observeScript_seesRelatedChangesAndDeletion() async throws {
        _ = try makeModel()
        let script = try await saveScript(title: "Original", viewedAt: 1)
        let scriptID = try XCTUnwrap(script.id)
        try await dbQueue.write { db in
            var sentence = Sentence(scriptId: scriptID, orderIndex: 0, englishText: "Original", koreanText: "")
            try sentence.insert(db)
            var chunk = Chunk(sentenceId: try XCTUnwrap(sentence.id), orderIndex: 0, englishText: "Original", koreanText: "")
            try chunk.insert(db)
        }
        let service = ScriptManagementService(scriptRepository: ScriptRepository(dbQueue: dbQueue))
        let initial = expectation(description: "initial script")
        let updated = expectation(description: "related content updated")
        let deleted = expectation(description: "script deleted")
        let observation = service.observeScript(id: scriptID) { snapshot in
            guard let snapshot else { deleted.fulfill(); return }
            if snapshot.script.title == "Original" { initial.fulfill() }
            if snapshot.script.title == "Updated" {
                XCTAssertEqual(snapshot.sentences.first?.sentence.englishText, "Updated")
                XCTAssertEqual(snapshot.sentences.first?.chunks.first?.englishText, "Updated")
                updated.fulfill()
            }
        } onError: { error in
            XCTFail("Observation failed: \(error)")
        }
        await fulfillment(of: [initial], timeout: 2)
        try await dbQueue.write { db in
            try db.execute(sql: "UPDATE script SET title = 'Updated' WHERE id = ?", arguments: [scriptID])
            try db.execute(sql: "UPDATE sentence SET englishText = 'Updated' WHERE scriptId = ?", arguments: [scriptID])
            try db.execute(sql: "UPDATE chunk SET englishText = 'Updated' WHERE sentenceId IN (SELECT id FROM sentence WHERE scriptId = ?)", arguments: [scriptID])
        }
        await fulfillment(of: [updated], timeout: 2)
        try await service.deleteScript(id: scriptID)
        await fulfillment(of: [deleted], timeout: 2)
        observation.cancel()
    }

    private var dbQueue: DatabaseQueue!

    private func makeModel() throws -> HomeListModel {
        let database = try AppDatabase.makeInMemory()
        dbQueue = database.dbQueue
        let repository = ScriptRepository(dbQueue: dbQueue)
        let service = ScriptManagementService(scriptRepository: repository)
        return HomeListModel(scriptService: service)
    }

    private func saveScript(
        title: String,
        viewedAt: TimeInterval
    ) async throws -> Script {
        try await dbQueue.write { db in
            var script = Script(
                title: title,
                createdAt: Date(timeIntervalSince1970: 0),
                lastViewedAt: Date(timeIntervalSince1970: viewedAt)
            )
            try script.insert(db)
            return script
        }
    }
}
