
import BettrAI
import Foundation
import GRDB

class ScriptRepository {
    private let dbQueue: DatabaseQueue

    // iOS 26.2의 MainActor deinit 런타임 오류를 우회한다. (swiftlang/swift@29245e4)
    nonisolated deinit {}

    init(dbQueue: DatabaseQueue) {
        self.dbQueue = dbQueue
    }

    // MARK: - Public Methods

    // MARK: Script
    func createScript(with scriptData: ScriptData) async throws -> Script {
        try await dbQueue.write { db in
            var script = Script.from(scriptData, createdAt: Date())
            try script.insert(db)

            let scriptId = try Self.insertedId(from: script.id, entity: "Script")
            try Self.insertSentences(scriptData.sentences, scriptId: scriptId, in: db)

            return script
        }
    }

    func fetchScript(id: Int64) async throws -> Script? {
        try await dbQueue.read { db in
            try Script.fetchOne(db, key: id)
        }
    }

    func fetchAllScripts() async throws -> [Script] {
        try await dbQueue.read { db in
            try Script.fetchAll(db)
        }
    }

    func fetchScriptWithSentences(id: Int64) async throws -> (script: Script, sentences: [Sentence]) {
        try await dbQueue.read { db in
            let script = try Self.requireScript(id: id, in: db)
            let sentences = try Self.sentences(scriptId: id, in: db)
            return (script, sentences)
        }
    }

    func fetchScriptWithSentencesAndChunks(id: Int64) async throws -> (script: Script, sentences: [(sentence: Sentence, chunks: [Chunk])]) {
        try await dbQueue.read { db in
            guard let result = try Self.scriptContent(id: id, in: db) else {
                throw ScriptRepositoryError.notFound(message: "Script with ID \(id) not found.")
            }
            return result
        }
    }

    @MainActor
    func observeScripts(
        onChange: @escaping @MainActor ([Script]) -> Void,
        onError: @escaping @MainActor (Error) -> Void
    ) -> ScriptObservation {
        let cancellable = ValueObservation.tracking { db in
            try Script.fetchAll(db)
        }.start(in: dbQueue, onError: onError, onChange: onChange)
        return ScriptObservation { cancellable.cancel() }
    }

    @MainActor
    func observeScript(
        id: Int64,
        onChange: @escaping @MainActor (ScriptContentSnapshot?) -> Void,
        onError: @escaping @MainActor (Error) -> Void
    ) -> ScriptObservation {
        let cancellable = ValueObservation.tracking { db in
            try Self.scriptContent(id: id, in: db)
        }.start(in: dbQueue, onError: onError, onChange: onChange)
        return ScriptObservation { cancellable.cancel() }
    }

    func fetchFeedbackSnapshot(scriptId: Int64, summaryId: Int64?) async throws -> FeedbackSnapshot {
        try await dbQueue.read { db in
            let script = try Self.requireScript(id: scriptId, in: db)
            let sentences = try Self.sentences(scriptId: scriptId, in: db)
            let summaries = try FeedbackSummary.filter(Column("scriptId") == scriptId).fetchAll(db)
            let details: [FeedbackDetail]
            if let summaryId {
                details = try FeedbackDetail.fetchAll(db, sql: """
                    SELECT * FROM feedback_detail WHERE feedbackSummaryId = ?
                    AND feedbackSummaryId IN (SELECT id FROM feedback_summary WHERE scriptId = ?)
                    """, arguments: [summaryId, scriptId])
            } else {
                details = try FeedbackDetail.fetchAll(db, sql: """
                    SELECT * FROM feedback_detail
                    WHERE feedbackSummaryId IN (SELECT id FROM feedback_summary WHERE scriptId = ?)
                    """, arguments: [scriptId])
            }
            return FeedbackSnapshot(script: script, sentences: sentences, summaries: summaries, details: details)
        }
    }

    func deleteScript(id: Int64) async throws {
        try await dbQueue.write { db in
            if try Script.deleteOne(db, key: id) == false {
                throw ScriptRepositoryError.notFound(message: "Script with ID \(id) not found.")
            }
        }
    }
    
    func updateScriptTitle(id: Int64, newTitle: String) async throws {
        try await dbQueue.write { db in
            let updatedCount = try Script.filter(key: id).updateAll(db, Column("title").set(to: newTitle))
            guard updatedCount == 1 else {
                throw ScriptRepositoryError.notFound(message: "Script with ID \(id) not found.")
            }
        }
    }

    func updateLastViewedAt(id: Int64, viewedAt: Date) async throws {
        try await dbQueue.write { db in
            let updatedCount = try Script.filter(key: id).updateAll(db, Column("lastViewedAt").set(to: viewedAt))
            guard updatedCount == 1 else {
                throw ScriptRepositoryError.notFound(message: "Script with ID \(id) not found.")
            }
        }
    }

    // MARK: Sentence
    func fetchSentences(forScriptId scriptId: Int64) async throws -> [Sentence] {
        try await dbQueue.read { db in
            try Sentence
                .filter(Column("scriptId") == scriptId)
                .order(Column("orderIndex"))
                .fetchAll(db)
        }
    }

    // MARK: Chunk
    func fetchChunks(forSentenceId sentenceId: Int64) async throws -> [Chunk] {
        try await dbQueue.read { db in
            try Chunk
                .filter(Column("sentenceId") == sentenceId)
                .order(Column("orderIndex"))
                .fetchAll(db)
        }
    }

    // MARK: FeedbackSummary
    func fetchAllFeedbackSummaries() async throws -> [FeedbackSummary] {
        try await dbQueue.read { db in
            try FeedbackSummary.fetchAll(db)
        }
    }

    func fetchFeedbackSummaries(forScriptId scriptId: Int64) async throws -> [FeedbackSummary] {
        try await dbQueue.read { db in
            try FeedbackSummary.filter(Column("scriptId") == scriptId).fetchAll(db)
        }
    }
    
    func createFeedbackSummaryWithDetails(
        scriptId: Int64,
        sessionID: String,
        createdAt: Date,
        sentences: [String],
        accuracy: Double,
        missingWordCount: Int,
        addedWordCount: Int,
        replacedWordCount: Int,
        practiceDuration: Double,
        feedbackDetailsData: [(wordDiff: WordDiff, originalText: String?, sentenceIndex: Int, wordIndex: Int)]
    ) async throws -> FeedbackSummary {
        // Define a temporary struct to hold pre-calculated values.
        // This struct is Sendable because all its properties are Sendable.
        struct DetailInfo: Sendable, Equatable {
            let wordDiffType: String
            let wordDiffExpected: String?
            let wordDiffActual: String?
            let originalText: String?
            let sentenceIndex: Int
            let wordIndex: Int
        }

        // Map the input data to the Sendable struct *before* the closure.
        // The access to `dbTypeValue` and other properties happens here, on the original actor.
        let detailInfos = feedbackDetailsData.map { detailData -> DetailInfo in
            let wordDiff = detailData.wordDiff
            return DetailInfo(
                wordDiffType: wordDiff.dbTypeValue,
                wordDiffExpected: {
                    switch wordDiff {
                    case .missing(let expected), .replaced(let expected, _): return expected
                    default: return nil
                    }
                }(),
                wordDiffActual: {
                    switch wordDiff {
                    case .extra(let actual), .replaced(_, let actual): return actual
                    default: return nil
                    }
                }(),
                originalText: detailData.originalText,
                sentenceIndex: detailData.sentenceIndex,
                wordIndex: detailData.wordIndex
            )
        }

        guard let uuid = UUID(uuidString: sessionID) else {
            throw ScriptRepositoryError.validationError(message: "Invalid feedback session ID.")
        }
        let sessionID = uuid.uuidString.lowercased()
        let snapshot = String(decoding: try JSONEncoder().encode(sentences), as: UTF8.self)

        return try await dbQueue.write { db in
            if let existing = try FeedbackSummary.filter(Column("sessionID") == sessionID).fetchOne(db) {
                let saved = try FeedbackDetail.filter(Column("feedbackSummaryId") == existing.id)
                    .order(Column("id")).fetchAll(db).map {
                        DetailInfo(wordDiffType: $0.wordDiffType, wordDiffExpected: $0.wordDiffExpected,
                                   wordDiffActual: $0.wordDiffActual, originalText: $0.originalText,
                                   sentenceIndex: $0.sentenceIndex, wordIndex: $0.wordIndex)
                    }
                guard existing.scriptId == scriptId, existing.accuracy == accuracy,
                      existing.missingWordCount == missingWordCount, existing.addedWordCount == addedWordCount,
                      existing.replacedWordCount == replacedWordCount, existing.practiceDuration == practiceDuration,
                      abs(existing.createdAt.timeIntervalSince(createdAt)) < 0.001,
                      existing.sentenceSnapshot == snapshot, saved == detailInfos else {
                    throw ScriptRepositoryError.validationError(message: "Conflicting feedback session ID.")
                }
                return existing
            }
            var summary = FeedbackSummary(
                scriptId: scriptId,
                accuracy: accuracy,
                missingWordCount: missingWordCount,
                addedWordCount: addedWordCount,
                replacedWordCount: replacedWordCount,
                practiceDuration: practiceDuration,
                createdAt: createdAt,
                sessionID: sessionID,
                sentenceSnapshot: snapshot
            )
            try summary.insert(db)
            
            guard let summaryId = summary.id else {
                throw ScriptRepositoryError.databaseError(message: "Failed to get ID for created FeedbackSummary")
            }
            
            // Inside the @Sendable closure, only use the pre-calculated, Sendable data.
            for info in detailInfos {
                var detail = FeedbackDetail(
                    feedbackSummaryId: summaryId,
                    wordDiffType: info.wordDiffType,
                    wordDiffExpected: info.wordDiffExpected,
                    wordDiffActual: info.wordDiffActual,
                    originalText: info.originalText,
                    sentenceIndex: info.sentenceIndex,
                    wordIndex: info.wordIndex
                )
                try detail.insert(db)
            }
            
            return summary
        }
    }

    // MARK: - FeedbackDetail
    func fetchFeedbackDetails(forFeedbackSummaryId feedbackSummaryId: Int64) async throws -> [FeedbackDetail] {
        try await dbQueue.read { db in
            try FeedbackDetail.filter(Column("feedbackSummaryId") == feedbackSummaryId).fetchAll(db)
        }
    }
    
    // MARK: - Word
    nonisolated func save(word: inout Word, in db: Database) throws -> Word {
        try word.save(db)
        return word
    }

    nonisolated func fetchWords(forScriptId scriptId: Int64, in db: Database) throws -> [Word] {
        try Word
            .filter(Column("scriptId") == scriptId)
            .order(Column("orderIndex"))
            .fetchAll(db)
    }

    // MARK: - Private Methods
    private nonisolated static func scriptContent(id: Int64, in db: Database) throws -> ScriptContentSnapshot? {
        guard let script = try Script.fetchOne(db, key: id) else { return nil }
        let sentences = try Self.sentences(scriptId: id, in: db)
        let chunks = try Chunk.fetchAll(db, sql: """
            SELECT * FROM chunk
            WHERE sentenceId IN (SELECT id FROM sentence WHERE scriptId = ?)
            ORDER BY sentenceId, orderIndex
            """, arguments: [id])
        let chunksBySentence = Dictionary(grouping: chunks, by: \.sentenceId)
        return (script, sentences.map { sentence in
            (sentence: sentence, chunks: sentence.id.flatMap { chunksBySentence[$0] } ?? [])
        })
    }

    private nonisolated static func requireScript(id: Int64, in db: Database) throws -> Script {
        guard let script = try Script.fetchOne(db, key: id) else {
            throw ScriptRepositoryError.notFound(message: "Script with ID \(id) not found.")
        }
        return script
    }

    private nonisolated static func sentences(scriptId: Int64, in db: Database) throws -> [Sentence] {
        try Sentence.filter(Column("scriptId") == scriptId).order(Column("orderIndex")).fetchAll(db)
    }

    private nonisolated static func insertSentences(
        _ sentenceData: [SentenceData],
        scriptId: Int64,
        in db: Database
    ) throws {
        for data in sentenceData {
            var sentence = Sentence.from(data, scriptId: scriptId)
            try sentence.insert(db)

            let sentenceId = try insertedId(from: sentence.id, entity: "Sentence")
            try insertChunks(data.chunks, sentenceId: sentenceId, in: db)
        }
    }

    private nonisolated static func insertChunks(
        _ chunkData: [ChunkData],
        sentenceId: Int64,
        in db: Database
    ) throws {
        for data in chunkData {
            var chunk = Chunk.from(data, sentenceId: sentenceId)
            try chunk.insert(db)
        }
    }

    private nonisolated static func insertedId(from id: Int64?, entity: String) throws -> Int64 {
        guard let id else {
            throw ScriptRepositoryError.databaseError(message: "Failed to get ID for created \(entity)")
        }

        return id
    }
}
