import Foundation
import GRDB
import XCTest
@testable import Bettr

final class DiskDatabaseRecoveryTests: XCTestCase {
    private enum FixtureError: Error { case migration }

    func test_legacyMigrationFailure_thenRestoresAndRetriesWithRelationshipsIntact() throws {
        try withDatabaseURL { url in
            try AppDatabaseMigratorTests.makeLegacyDatabase(at: url)
            var failing = DatabaseMigrator()
            failing.registerMigration("v1_initial_schema") { db in
                try db.execute(sql: "UPDATE script SET title = 'partial'")
                throw FixtureError.migration
            }
            XCTAssertThrowsError(try AppDatabase.openDisk(at: url, migrator: failing))
            XCTAssertTrue(FileManager.default.fileExists(atPath: AppDatabase.backupURL(for: url).path))
            try assertFixture(at: AppDatabase.backupURL(for: url))
            XCTAssertThrowsError(try AppDatabase.openDisk(at: url))
            try assertFixture(at: AppDatabase.backupURL(for: url))
            try AppDatabase.restoreBackup(at: url)
            try assertFixture(at: url)
            let database = try AppDatabase.openDisk(at: url)
            try assertFixture(database.dbQueue)
            XCTAssertFalse(FileManager.default.fileExists(atPath: AppDatabase.backupURL(for: url).path))
        }
    }

    func test_v1MigrationFailure_thenRestoresAndRetriesWithRelationshipsIntact() throws {
        try withDatabaseURL { url in
            try AppDatabaseMigratorTests.makeLegacyDatabase(at: url)
            do { _ = try AppDatabase.openDisk(at: url) }
            var failing = AppDatabaseMigrator.migrator
            failing.registerMigration("v2_test") { db in
                try db.execute(sql: "DELETE FROM sentence")
                throw FixtureError.migration
            }
            XCTAssertThrowsError(try AppDatabase.openDisk(at: url, migrator: failing))
            try assertFixture(at: AppDatabase.backupURL(for: url))
            try AppDatabase.restoreBackup(at: url)
            try assertFixture(at: url)
            var successful = AppDatabaseMigrator.migrator
            successful.registerMigration("v2_test") { db in
                try db.execute(sql: "CREATE TABLE test_upgrade (id INTEGER PRIMARY KEY)")
            }
            let database = try AppDatabase.openDisk(at: url, migrator: successful)
            try assertFixture(database.dbQueue)
            try database.dbQueue.read { db in
                XCTAssertEqual(try successful.appliedIdentifiers(db),
                               ["v1_initial_schema", "v2_word_batches", "v3_feedback_identity", "v2_test"])
            }
        }
    }

    func test_open_whenNewerSchemaExists_thenFailsWithoutChangingData() throws {
        try withDatabaseURL { url in
            try AppDatabaseMigratorTests.makeLegacyDatabase(at: url)
            var newer = AppDatabaseMigrator.migrator
            newer.registerMigration("v2_test") { _ in }
            do { _ = try AppDatabase.openDisk(at: url, migrator: newer) }
            XCTAssertThrowsError(try AppDatabase.openDisk(at: url))
            try assertFixture(at: url)
        }
    }

    func test_restore_whenBackupMissing_thenDoesNotModifyDatabase() throws {
        try withDatabaseURL { url in
            try AppDatabaseMigratorTests.makeLegacyDatabase(at: url)
            XCTAssertThrowsError(try AppDatabase.restoreBackup(at: url))
            try assertFixture(at: url)
        }
    }

    func test_failedOpen_thenPropagatesErrorWithoutCreatingDatabase() throws {
        try withDatabaseURL { url in
            let unavailable = url.appendingPathComponent("missing").appendingPathComponent("database.sqlite")
            XCTAssertThrowsError(try AppDatabase.openDisk(at: unavailable))
            XCTAssertFalse(FileManager.default.fileExists(atPath: unavailable.path))
        }
    }

    func test_backupRemains_whenOriginalIsMissing_thenOpenDoesNotCreateEmptyDatabase() throws {
        try withDatabaseURL { url in
            let backup = AppDatabase.backupURL(for: url)
            try AppDatabaseMigratorTests.makeLegacyDatabase(at: backup)
            XCTAssertThrowsError(try AppDatabase.openDisk(at: url))
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
            try AppDatabase.restoreBackup(at: url)
            try assertFixture(at: url)
        }
    }

    private func withDatabaseURL(_ test: (URL) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try test(directory.appendingPathComponent("database.sqlite"))
    }

    private func assertFixture(at url: URL) throws {
        let queue = try DatabaseQueue(path: url.path)
        try assertFixture(queue)
    }

    private func assertFixture(_ queue: DatabaseQueue) throws {
        try queue.read { db in
            XCTAssertEqual(try String.fetchOne(db, sql: "SELECT title FROM script WHERE id = 1"), "Legacy script")
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM sentence JOIN chunk ON chunk.sentenceId = sentence.id JOIN script ON script.id = sentence.scriptId"), 1)
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM feedback_detail JOIN feedback_summary ON feedback_detail.feedbackSummaryId = feedback_summary.id JOIN script ON script.id = feedback_summary.scriptId"), 1)
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM word JOIN script ON word.scriptId = script.id"), 1)
            XCTAssertNoThrow(try db.checkForeignKeys())
        }
    }
}
