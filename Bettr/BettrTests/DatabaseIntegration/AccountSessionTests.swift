import BettrAI
import Foundation
import GRDB
import SwiftUI
import XCTest
@testable import Bettr

@MainActor
final class AccountSessionTests: XCTestCase {
    func test_claimLocalData_thenReopensOfflineAndIsolatesOtherAccounts() async throws {
        try await withStore { store in
            let alice = try LocalAccountID(externalID: "alice")
            let bob = try LocalAccountID(externalID: "bob")
            let local = try store.open(.local)
            try insertFixture(local, title: "Local")
            try local.dbQueue.close()

            try store.claimLocalData(for: alice)
            try store.claimLocalData(for: alice) // interrupted first connection is retryable
            XCTAssertEqual(try store.selectedAccount(), .account(alice))
            let aliceDB = try store.open(.account(alice))
            XCTAssertEqual(try titles(aliceDB), ["Local"])
            try aliceDB.dbQueue.read { db in XCTAssertNoThrow(try db.checkForeignKeys()) }
            try aliceDB.dbQueue.close()
            let bobDB = try store.open(.account(bob))
            XCTAssertEqual(try titles(bobDB), [])
            try insertFixture(bobDB, title: "Bob")
            try bobDB.dbQueue.close()
            XCTAssertThrowsError(try store.open(.local))
            XCTAssertThrowsError(try store.claimLocalData(for: bob))
            let reopened = try store.open(.account(alice))
            XCTAssertEqual(try titles(reopened), ["Local"])
            try reopened.dbQueue.close()
        }
    }

    func test_claimLocalData_whenDestinationExists_thenDoesNotMergeOrOverwrite() async throws {
        try await withStore { store in
            let alice = try LocalAccountID(externalID: "alice")
            let local = try store.open(.local)
            try insertFixture(local, title: "Local")
            try local.dbQueue.close()
            let existing = try store.open(.account(alice))
            try insertFixture(existing, title: "Existing")
            try existing.dbQueue.close()
            XCTAssertThrowsError(try store.claimLocalData(for: alice))
            let reopenedLocal = try store.open(.local)
            XCTAssertEqual(try titles(reopenedLocal), ["Local"])
            try reopenedLocal.dbQueue.close()
            let reopenedAccount = try store.open(.account(alice))
            XCTAssertEqual(try titles(reopenedAccount), ["Existing"])
            try reopenedAccount.dbQueue.close()
        }
    }

    func test_switchAccount_thenClosesOldDatabaseAndClearsEveryScene() async throws {
        try await withStore { store in
            let alice = try LocalAccountID(externalID: "alice")
            let bob = try LocalAccountID(externalID: "bob")
            var opened: [AppDatabase] = []
            let controller = AccountSessionController(store: store) { database in
                opened.append(database)
                return try PreviewComposition.make(database: database)
            }
            controller.start()
            let localSession = try XCTUnwrap(controller.session)
            let first = AccountScene(composition: localSession.composition)
            let second = AccountScene(composition: localSession.composition)
            var invalidated = false
            _ = localSession.onInvalidation { invalidated = true }
            localSession.register(first)
            localSession.register(second)
            first.router.push(Route.memorization(scriptId: 1, scriptTitle: "Local"))
            second.router.push(Route.memorization(scriptId: 2, scriptTitle: "Local"))
            first.home.startObserving()
            await second.home.refresh()
            XCTAssertNotNil(second.home.scripts)
            controller.switchAccount(to: .account(alice), claimLocalData: true)
            XCTAssertFalse(controller.failed)
            XCTAssertTrue(invalidated)
            XCTAssertFalse(localSession.isActive)
            XCTAssertTrue(first.router.path.isEmpty)
            XCTAssertTrue(second.router.path.isEmpty)
            XCTAssertNil(second.home.scripts)
            await second.home.refresh()
            XCTAssertNil(second.home.scripts)
            do {
                _ = try await opened[0].dbQueue.read { db in try Int.fetchOne(db, sql: "SELECT 1") }
                XCTFail("The previous account database must be closed")
            } catch {}
            let oldHome = try XCTUnwrap(controller.session).composition.makeHomeListModel()
            controller.switchAccount(to: .account(bob))
            XCTAssertFalse(controller.failed)
            await oldHome.refresh()
            XCTAssertNil(oldHome.scripts)
            let newHome = try XCTUnwrap(controller.session).composition.makeHomeListModel()
            await newHome.refresh()
            XCTAssertEqual(newHome.scripts?.count, 0)
            XCTAssertEqual(try store.selectedAccount(), .account(bob))
            try controller.session?.invalidate()
        }
    }

    func test_invalidation_whenCallbackUnregistersScene_thenStillClearsAllScenes() throws {
        let composition = try PreviewComposition.make()
        let session = AccountSession(composition: composition)
        let first = AccountScene(composition: composition)
        let second = AccountScene(composition: composition)
        session.register(first)
        session.register(second)
        second.router.push(Route.memorization(scriptId: 1, scriptTitle: "Old"))
        _ = session.onInvalidation { session.unregister(first) }
        try session.invalidate()
        XCTAssertTrue(second.router.path.isEmpty)
    }

    func test_sceneRelease_whenSynchronous_thenReleasesHome() throws {
        let composition = try PreviewComposition.make()
        var scene: AccountScene? = AccountScene(composition: composition)
        weak var home = scene?.home
        XCTAssertNotNil(home)
        scene = nil
        XCTAssertNil(home)
    }

    func test_sessionRelease_whenSynchronous_thenReleasesRegisteredSceneAndHome() throws {
        let composition = try PreviewComposition.make()
        var session: AccountSession? = AccountSession(composition: composition)
        var scene: AccountScene? = AccountScene(composition: composition)
        weak var releasedScene = scene
        weak var home = scene?.home
        session?.register(try XCTUnwrap(scene))
        scene = nil
        XCTAssertNotNil(home)
        session = nil
        XCTAssertNil(releasedScene)
        XCTAssertNil(home)
    }

    func test_switchFailure_thenNeverFallsBackToPreviousAccount() async throws {
        try await withStore { store in
            let alice = try LocalAccountID(externalID: "alice")
            let controller = AccountSessionController(store: store) { try PreviewComposition.make(database: $0) }
            controller.start()
            let destination = try store.databaseURL(for: .account(alice))
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("not a database".utf8).write(to: destination)
            controller.switchAccount(to: .account(alice))
            XCTAssertNil(controller.session)
            XCTAssertTrue(controller.failed)
            XCTAssertEqual(try store.selectedAccount(), .account(alice))
            controller.retry()
            XCTAssertNil(controller.session)
            XCTAssertTrue(controller.failed)
            let restarted = AccountSessionController(store: store) { try PreviewComposition.make(database: $0) }
            restarted.start()
            XCTAssertNil(restarted.session)
            XCTAssertTrue(restarted.failed)
        }
    }

    func test_interruptedClaim_thenStartupFinishesClaimBeforeOpening() async throws {
        try await withStore { store in
            let alice = try LocalAccountID(externalID: "alice")
            let local = try store.open(.local)
            try insertFixture(local, title: "Local")
            try local.dbQueue.close()
            store.beginClaim(alice)
            let controller = AccountSessionController(store: store) { try PreviewComposition.make(database: $0) }
            controller.start()
            XCTAssertFalse(controller.failed)
            XCTAssertEqual(try store.selectedAccount(), .account(alice))
            XCTAssertNil(try store.pendingClaim())
            let home = try XCTUnwrap(controller.session).composition.makeHomeListModel()
            await home.refresh()
            XCTAssertEqual(home.scripts?.map(\.title), ["Local"])
            try controller.session?.invalidate()
        }
    }

    func test_interruptedClaimAfterOwnershipCommit_thenStartupFinishesWithoutDuplication() async throws {
        try await withStore { store in
            let alice = try LocalAccountID(externalID: "alice")
            let local = try store.open(.local)
            try insertFixture(local, title: "Local")
            try local.dbQueue.close()
            store.beginClaim(alice)
            try store.claimLocalData(for: alice)
            let controller = AccountSessionController(store: store) { try PreviewComposition.make(database: $0) }
            controller.start()
            XCTAssertFalse(controller.failed)
            XCTAssertNil(try store.pendingClaim())
            let home = try XCTUnwrap(controller.session).composition.makeHomeListModel()
            await home.refresh()
            XCTAssertEqual(home.scripts?.map(\.title), ["Local"])
            try controller.session?.invalidate()
        }
    }

    func test_pendingClaimWithMigrationBackup_thenRestoreKeepsClaimAcrossRetry() async throws {
        try await withStore { store in
            let alice = try LocalAccountID(externalID: "alice")
            try AppDatabaseMigratorTests.makeLegacyDatabase(at: AppDatabase.backupURL(for: store.legacyURL))
            store.beginClaim(alice)
            let controller = AccountSessionController(store: store) { try PreviewComposition.make(database: $0) }
            controller.start()
            XCTAssertTrue(controller.failed)
            XCTAssertEqual(controller.failedURL, store.legacyURL)
            controller.restore()
            XCTAssertFalse(controller.failed)
            XCTAssertNil(try store.pendingClaim())
            XCTAssertEqual(try store.selectedAccount(), .account(alice))
            XCTAssertThrowsError(try store.open(.local))
            let home = try XCTUnwrap(controller.session).composition.makeHomeListModel()
            await home.refresh()
            XCTAssertEqual(home.scripts?.map(\.title), ["Legacy script"])
            try controller.session?.invalidate()
        }
    }

    func test_lateWordExtractionAfterAccountSwitch_thenCannotWriteEitherAccount() async throws {
        try await withStore { store in
            let alice = try LocalAccountID(externalID: "alice")
            let bob = try LocalAccountID(externalID: "bob")
            let extractor = SuspendedAccountWordExtractor()
            let controller = AccountSessionController(store: store) { database in
                try PreviewComposition.make(database: database, wordExtractor: extractor)
            }
            controller.switchAccount(to: .account(alice))
            let aliceSession = try XCTUnwrap(controller.session)
            let initial = aliceSession.composition.makeMemorizationView(scriptId: 1, scriptTitle: "Fixture")
            let created = try await initial.viewModel.scriptService.createScript(scriptData: ScriptData(
                title: "Fixture", sentences: [SentenceData(orderIndex: 0, englishText: "Hello", koreanText: "안녕", chunks: [
                    ChunkData(orderIndex: 0, englishText: "Hello", koreanText: "안녕")
                ])]
            ))
            let view = aliceSession.composition.makeMemorizationView(scriptId: try XCTUnwrap(created.id), scriptTitle: "Fixture")
            let task = Task { await view.wordListViewModel.loadWords() }
            await extractor.waitUntilStarted()
            controller.switchAccount(to: .account(bob))
            extractor.complete()
            await task.value
            XCTAssertTrue(view.wordListViewModel.words.isEmpty)
            let bobDB = try store.open(.account(bob))
            let bobCount = try await bobDB.dbQueue.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM word") }
            XCTAssertEqual(bobCount, 0)
            try bobDB.dbQueue.close()
            let aliceDB = try store.open(.account(alice))
            let aliceCount = try await aliceDB.dbQueue.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM word") }
            XCTAssertEqual(aliceCount, 0)
            try aliceDB.dbQueue.close()
            try controller.session?.invalidate()
        }
    }

    func test_pendingLegacyRecovery_thenShowsBackupAndCanRestore() async throws {
        try await withStore { store in
            let backup = AppDatabase.backupURL(for: store.legacyURL)
            try AppDatabaseMigratorTests.makeLegacyDatabase(at: backup)
            let controller = AccountSessionController(store: store) { try PreviewComposition.make(database: $0) }
            controller.start()
            XCTAssertTrue(controller.failed)
            XCTAssertEqual(controller.failedURL, store.legacyURL)
            XCTAssertFalse(FileManager.default.fileExists(atPath: store.legacyURL.path))
            controller.restore()
            XCTAssertFalse(controller.failed)
            let home = try XCTUnwrap(controller.session).composition.makeHomeListModel()
            await home.refresh()
            XCTAssertEqual(home.scripts?.map(\.title), ["Legacy script"])
            try controller.session?.invalidate()
        }
    }

    func test_pendingLegacyRecoveryWithSavedLocalSelection_thenCanRestore() async throws {
        try await withStore { store in
            store.saveSelection(.local)
            try AppDatabaseMigratorTests.makeLegacyDatabase(at: AppDatabase.backupURL(for: store.legacyURL))
            let controller = AccountSessionController(store: store) { try PreviewComposition.make(database: $0) }
            controller.start()
            XCTAssertTrue(controller.failed)
            XCTAssertEqual(controller.failedURL, store.legacyURL)
            controller.restore()
            XCTAssertFalse(controller.failed)
            let home = try XCTUnwrap(controller.session).composition.makeHomeListModel()
            await home.refresh()
            XCTAssertEqual(home.scripts?.map(\.title), ["Legacy script"])
            try controller.session?.invalidate()
        }
    }

    func test_failedClaim_thenExplicitlyChooseDifferentAccountWithoutImport() async throws {
        try await withStore { store in
            let alice = try LocalAccountID(externalID: "alice")
            let bob = try LocalAccountID(externalID: "bob")
            let existing = try store.open(.account(alice))
            try insertFixture(existing, title: "Existing")
            try existing.dbQueue.close()
            let local = try store.open(.local)
            try insertFixture(local, title: "Local")
            try local.dbQueue.close()
            let controller = AccountSessionController(store: store) { try PreviewComposition.make(database: $0) }
            controller.start()
            controller.switchAccount(to: .account(alice), claimLocalData: true)
            XCTAssertNil(controller.session)
            XCTAssertTrue(controller.failed)
            XCTAssertEqual(try store.pendingClaim(), alice)
            controller.switchAccount(to: .account(bob))
            XCTAssertFalse(controller.failed)
            XCTAssertNil(try store.pendingClaim())
            let home = try XCTUnwrap(controller.session).composition.makeHomeListModel()
            await home.refresh()
            XCTAssertEqual(home.scripts?.count, 0)
            let preserved = try store.open(.local)
            XCTAssertEqual(try titles(preserved), ["Local"])
            try preserved.dbQueue.close()
            try controller.session?.invalidate()
        }
    }

    func test_explicitLocalSelectionAfterClaim_thenRestartDoesNotReopenOwner() async throws {
        try await withStore { store in
            let alice = try LocalAccountID(externalID: "alice")
            let controller = AccountSessionController(store: store) { try PreviewComposition.make(database: $0) }
            controller.start()
            controller.switchAccount(to: .account(alice), claimLocalData: true)
            XCTAssertFalse(controller.failed)
            controller.switchAccount(to: .local)
            XCTAssertTrue(controller.failed)
            XCTAssertNil(controller.session)
            XCTAssertEqual(try store.selectedAccount(), .local)
            let restarted = AccountSessionController(store: store) { try PreviewComposition.make(database: $0) }
            restarted.start()
            XCTAssertTrue(restarted.failed)
            XCTAssertNil(restarted.session)
        }
    }

    func test_ownerMetadataMissing_thenDoesNotTreatOwnedStoreAsUnowned() async throws {
        try await withStore { store in
            let alice = try LocalAccountID(externalID: "alice")
            let local = try store.open(.local)
            try insertFixture(local, title: "Local")
            try await local.dbQueue.write { db in
                try db.execute(sql: "CREATE TABLE local_store_owner (id INTEGER PRIMARY KEY, digest TEXT NOT NULL)")
            }
            try local.dbQueue.close()
            XCTAssertThrowsError(try store.open(.local))
            XCTAssertThrowsError(try store.claimLocalData(for: alice))
            let queue = try DatabaseQueue(path: store.legacyURL.path)
            let title = try await queue.read { db in try String.fetchOne(db, sql: "SELECT title FROM script") }
            XCTAssertEqual(title, "Local")
            try queue.close()
        }
    }

    private func withStore(_ body: (AccountStore) async throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let suite = "AccountSessionTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        try await body(AccountStore(legacyURL: directory.appendingPathComponent("app_database.sqlite"), defaults: defaults))
    }

    private func insertFixture(_ database: AppDatabase, title: String) throws {
        try database.dbQueue.write { db in
            try db.execute(sql: "INSERT INTO script (title, createdAt, lastViewedAt) VALUES (?, '2025-01-01', '2025-01-01')", arguments: [title])
            try db.execute(sql: "INSERT INTO sentence (scriptId, orderIndex, englishText, koreanText) VALUES (1, 0, 'Sentence', '문장')")
            try db.execute(sql: "INSERT INTO chunk (sentenceId, orderIndex, englishText, koreanText) VALUES (1, 0, 'Chunk', '청크')")
        }
    }

    private func titles(_ database: AppDatabase) throws -> [String] {
        try database.dbQueue.read { db in try String.fetchAll(db, sql: "SELECT title FROM script ORDER BY id") }
    }
}

@MainActor
private final class SuspendedAccountWordExtractor: WordExtracting {
    private var continuation: CheckedContinuation<[WordData], Error>?
    private var started: CheckedContinuation<Void, Never>?

    func extractWords(from content: String) async throws -> [WordData] {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            started?.resume()
            started = nil
        }
    }

    func waitUntilStarted() async {
        if continuation != nil { return }
        await withCheckedContinuation { started = $0 }
    }

    func complete() {
        continuation?.resume(returning: [WordData(lemma: "late", pos: "형", meaning: "늦은")])
        continuation = nil
    }
}
