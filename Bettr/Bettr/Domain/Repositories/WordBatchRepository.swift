import BettrAI
import CryptoKit
import Foundation
import GRDB

/// 본문 버전은 현재 영어 문장 스냅샷의 해시다. #342의 본문 버전과 통합해야 한다.
nonisolated struct WordBatch: Sendable, Equatable {
    let id: String
    let contentVersion: String
    let words: [WordData]
}

nonisolated struct WordContent: Sendable {
    let version: String
    let text: String
}

nonisolated enum WordBatchApplyResult: Sendable, Equatable {
    case applied
    case alreadyApplied
    case conflict
    case staleContent
    case missingScript
}

nonisolated enum WordListSnapshot {
    case missing
    case available([Word])
}

final class WordBatchRepository {
    private let dbQueue: DatabaseQueue

    nonisolated deinit {}

    init(dbQueue: DatabaseQueue) {
        self.dbQueue = dbQueue
    }

    /// 기존 버전의 단어 행도 완료된 결과로 취급한다. 빈 결과는 배치 행으로 구분한다.
    func hasResult(scriptId: Int64) async throws -> Bool {
        try await dbQueue.read { db in
            try Self.hasResult(scriptId: scriptId, in: db)
        }
    }

    func content(scriptId: Int64) async throws -> WordContent? {
        try await dbQueue.read { db in
            try Self.content(scriptId: scriptId, in: db)
        }
    }

    /// 한 읽기 스냅샷에서 미생성과 성공한 빈 묶음을 구분한다.
    func snapshot(scriptId: Int64) async throws -> WordListSnapshot {
        try await dbQueue.read { db in
            guard try Script.fetchOne(db, key: scriptId) != nil else {
                throw ScriptRepositoryError.notFound(message: "Script not found.")
            }
            let words = try Word.filter(Column("scriptId") == scriptId)
                .order(Column("orderIndex"), Column("id")).fetchAll(db)
            if !words.isEmpty { return .available(words) }
            let hasResult = try Self.hasResult(scriptId: scriptId, in: db)
            return hasResult ? .available([]) : .missing
        }
    }

    /// 다른 결과를 덮어쓰지 않는다. 재적용은 ID와 내용이 모두 같을 때만 성공이다.
    func apply(_ batch: WordBatch, scriptId: Int64) async throws -> WordBatchApplyResult {
        try await dbQueue.write { db in
            guard let content = try Self.content(scriptId: scriptId, in: db) else { return .missingScript }
            guard content.version == batch.contentVersion else { return .staleContent }

            if let row = try Row.fetchOne(
                db,
                sql: "SELECT batchId, contentVersion FROM word_batch WHERE scriptId = ?",
                arguments: [scriptId]
            ) {
                let id: String = row["batchId"]
                let version: String = row["contentVersion"]
                let saved = try Self.words(scriptId: scriptId, in: db)
                return id == batch.id && version == batch.contentVersion && saved == batch.words
                    ? .alreadyApplied : .conflict
            }
            guard try !Self.hasResult(scriptId: scriptId, in: db) else { return .conflict }

            try db.execute(
                sql: "INSERT INTO word_batch (scriptId, batchId, contentVersion) VALUES (?, ?, ?)",
                arguments: [scriptId, batch.id, batch.contentVersion]
            )
            for (index, word) in batch.words.enumerated() {
                var entity = Word(
                    scriptId: scriptId,
                    lemma: word.lemma,
                    pos: word.pos,
                    meaning: word.meaning,
                    orderIndex: index
                )
                try entity.insert(db)
            }
            return .applied
        }
    }

    private nonisolated static func hasResult(scriptId: Int64, in db: Database) throws -> Bool {
        let batch = try Bool.fetchOne(
            db, sql: "SELECT EXISTS(SELECT 1 FROM word_batch WHERE scriptId = ?)", arguments: [scriptId]
        ) ?? false
        let words = try Bool.fetchOne(
            db, sql: "SELECT EXISTS(SELECT 1 FROM word WHERE scriptId = ?)", arguments: [scriptId]
        ) ?? false
        return batch || words
    }

    private nonisolated static func content(scriptId: Int64, in db: Database) throws -> WordContent? {
        guard try Script.fetchOne(db, key: scriptId) != nil else { return nil }
        let sentences = try Sentence.filter(Column("scriptId") == scriptId)
            .order(Column("orderIndex"), Column("id")).fetchAll(db)
        let texts = sentences.map(\.englishText)
        let data = try JSONEncoder().encode(texts)
        let version = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return WordContent(version: version, text: texts.joined(separator: " "))
    }

    private nonisolated static func words(scriptId: Int64, in db: Database) throws -> [WordData] {
        try Word.filter(Column("scriptId") == scriptId).order(Column("orderIndex"), Column("id"))
            .fetchAll(db).map { WordData(lemma: $0.lemma, pos: $0.pos, meaning: $0.meaning) }
    }
}
