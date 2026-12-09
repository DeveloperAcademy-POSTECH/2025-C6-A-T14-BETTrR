//
//  AppDatabase.swift
//  Bettr
//
//  Created by oliver on 10/30/25.
//

import Foundation
import GRDB

final class AppDatabase {
    let dbQueue: DatabaseQueue

    // iOS 26.2의 MainActor deinit 런타임 오류를 우회한다. (swiftlang/swift@29245e4)
    nonisolated deinit {}
    
    // MARK: - Initialization
    
    private init(dbQueue: DatabaseQueue) {
        self.dbQueue = dbQueue
    }
    
    // 테스트용 인메모리 데이터베이스
    static func makeInMemory() throws -> AppDatabase {
        let dbQueue = try DatabaseQueue()
        try AppDatabaseMigrator.migrate(dbQueue)
        return AppDatabase(dbQueue: dbQueue)
    }

    /// 기존 DB의 미완료 마이그레이션은 일관된 SQLite 백업을 남긴 뒤 실행합니다.
    /// 실패 시 원본과 백업을 유지하며 호출자가 재시도 또는 복원을 선택합니다.
    static func openDisk(
        at url: URL,
        migrator: DatabaseMigrator = AppDatabaseMigrator.migrator
    ) throws -> AppDatabase {
        let existed = FileManager.default.fileExists(atPath: url.path)
        let queue = try DatabaseQueue(path: url.path)
        let completed = try queue.read { db in
            guard try !migrator.hasBeenSuperseded(db) else {
                throw DiskDatabaseError.newerSchema
            }
            return try migrator.hasCompletedMigrations(db)
        }
        let backup = backupURL(for: url)
        // 남은 백업은 이전 시도의 복구 지점입니다. 마이그레이션이 중간에
        // 완료됐는지 추측하여 덮거나 삭제하지 않고 명시적 복원을 요구합니다.
        if FileManager.default.fileExists(atPath: backup.path) {
            throw DiskDatabaseError.pendingRecovery
        }
        if existed && !completed {
            try makeBackup(of: queue, at: backup)
        }
        try migrator.migrate(queue)
        // 성공한 마이그레이션에만 임시 복구 지점을 정리합니다. 실패하면 보존합니다.
        if FileManager.default.fileExists(atPath: backup.path) {
            try FileManager.default.removeItem(at: backup)
        }
        return AppDatabase(dbQueue: queue)
    }

    /// 활성 연결이 모두 해제된 상태에서만 호출합니다. SQLite backup은 WAL도 포함합니다.
    static func restoreBackup(at url: URL) throws {
        let backup = backupURL(for: url)
        guard FileManager.default.fileExists(atPath: backup.path) else {
            throw DiskDatabaseError.noBackup
        }
        var configuration = Configuration()
        configuration.readonly = true
        let source = try DatabaseQueue(path: backup.path, configuration: configuration)
        let destination = try DatabaseQueue(path: url.path)
        try source.backup(to: destination)
        try destination.close()
        try source.close()
        try FileManager.default.removeItem(at: backup)
    }

    static func backupURL(for url: URL) -> URL {
        url.appendingPathExtension("pre-migration-backup")
    }

    private static func makeBackup(of queue: DatabaseQueue, at backup: URL) throws {
        let temporary = backup.deletingLastPathComponent()
            .appendingPathComponent(".\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: temporary) }
        let destination = try DatabaseQueue(path: temporary.path)
        try queue.backup(to: destination)
        try destination.close()
        try FileManager.default.moveItem(at: temporary, to: backup)
    }

    static func defaultDatabaseURL() -> URL {
        let fileManager = FileManager.default
        let urls = fileManager.urls(for: .documentDirectory, in: .userDomainMask)
        return urls[0].appendingPathComponent("app_database.sqlite")
    }
}

enum DiskDatabaseError: Error {
    case newerSchema
    case noBackup
    case pendingRecovery
}
