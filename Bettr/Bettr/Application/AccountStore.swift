import CryptoKit
import Foundation
import GRDB

/// 외부 계정 식별자는 파일 이름이나 환경설정에 직접 기록하지 않습니다.
struct LocalAccountID: Hashable {
    let digest: String

    init(externalID: String) throws {
        guard !externalID.isEmpty else { throw AccountStoreError.invalidAccount }
        digest = SHA256.hash(data: Data(externalID.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    init(digest: String) throws {
        guard digest.utf8.count == 64,
              digest.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw AccountStoreError.invalidAccount
        }
        self.digest = digest
    }
}

enum LocalAccount: Equatable {
    case local
    case account(LocalAccountID)
}

enum AccountStoreError: Error {
    case invalidAccount
    case localDataAlreadyOwned
    case destinationAlreadyExists
    case invalidOwner
}

/// 레거시 파일 자체를 첫 계정의 저장소로 귀속합니다. 복사 중 누락이나 중복이 없습니다.
@MainActor
final class AccountStore {
    let legacyURL: URL
    private let defaults: UserDefaults
    private let selectionKey: String

    init(legacyURL: URL, defaults: UserDefaults, selectionKey: String = "activeLocalAccount") {
        self.legacyURL = legacyURL
        self.defaults = defaults
        self.selectionKey = selectionKey
    }

    func selectedAccount() throws -> LocalAccount {
        if let selection = defaults.string(forKey: selectionKey) {
            if selection == "local" { return .local }
            let digest = selection.hasPrefix("claim:") ? String(selection.dropFirst(6)) : selection
            return .account(try LocalAccountID(digest: digest))
        }
        // 첫 귀속과 선택 저장 사이에 앱이 중단되었더라도 소유자를 잃지 않습니다.
        if let owner = try legacyOwner() { return .account(owner) }
        return .local
    }

    func pendingClaim() throws -> LocalAccountID? {
        guard let selection = defaults.string(forKey: selectionKey), selection.hasPrefix("claim:") else {
            return nil
        }
        return try LocalAccountID(digest: String(selection.dropFirst(6)))
    }

    func beginClaim(_ id: LocalAccountID) {
        defaults.set("claim:" + id.digest, forKey: selectionKey)
    }

    func saveSelection(_ account: LocalAccount) {
        switch account {
        case .local: defaults.set("local", forKey: selectionKey)
        case .account(let id): defaults.set(id.digest, forKey: selectionKey)
        }
    }

    func databaseURL(for account: LocalAccount) throws -> URL {
        let owner = try legacyOwner()
        switch account {
        case .local:
            guard owner == nil else { throw AccountStoreError.localDataAlreadyOwned }
            return legacyURL
        case .account(let id):
            if owner == id { return legacyURL }
            return accountURL(id)
        }
    }

    /// 사용자 동의 후, 활성 연결과 대기 중인 작업을 종료한 다음에만 호출합니다.
    func claimLocalData(for id: LocalAccountID) throws {
        if let owner = try legacyOwner() {
            guard owner == id else { throw AccountStoreError.localDataAlreadyOwned }
            return
        }
        let destination = accountURL(id)
        guard !FileManager.default.fileExists(atPath: destination.path),
              !FileManager.default.fileExists(atPath: AppDatabase.backupURL(for: destination).path) else {
            throw AccountStoreError.destinationAlreadyExists
        }
        let database = try AppDatabase.openDisk(at: legacyURL)
        try database.dbQueue.write { db in
            try db.execute(sql: "CREATE TABLE IF NOT EXISTS local_store_owner (id INTEGER PRIMARY KEY CHECK (id = 1), digest TEXT NOT NULL)")
            try db.execute(sql: "INSERT INTO local_store_owner (id, digest) VALUES (1, ?)", arguments: [id.digest])
        }
        try database.dbQueue.close()
    }

    func open(_ account: LocalAccount) throws -> AppDatabase {
        let url = try databaseURL(for: account)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        return try AppDatabase.openDisk(at: url)
    }

    private func accountURL(_ id: LocalAccountID) -> URL {
        legacyURL.deletingLastPathComponent()
            .appendingPathComponent("AccountStores", isDirectory: true)
            .appendingPathComponent(id.digest + ".sqlite")
    }

    private func legacyOwner() throws -> LocalAccountID? {
        guard !FileManager.default.fileExists(atPath: AppDatabase.backupURL(for: legacyURL).path) else {
            throw DiskDatabaseError.pendingRecovery
        }
        guard FileManager.default.fileExists(atPath: legacyURL.path) else { return nil }
        var configuration = Configuration()
        configuration.readonly = true
        let queue = try DatabaseQueue(path: legacyURL.path, configuration: configuration)
        let digest: String? = try queue.read { db in
            guard try db.tableExists("local_store_owner") else { return nil }
            guard let digest = try String.fetchOne(db, sql: "SELECT digest FROM local_store_owner WHERE id = 1") else {
                throw AccountStoreError.invalidOwner
            }
            return digest
        }
        if let digest { return try LocalAccountID(digest: digest) }
        return nil
    }
}
