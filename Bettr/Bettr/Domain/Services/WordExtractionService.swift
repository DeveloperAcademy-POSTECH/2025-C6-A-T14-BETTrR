import BettrAI
import Foundation
import GRDB

@MainActor
protocol WordExtractionServicing {
    func fetchSnapshot(for scriptId: Int64) async throws -> WordListSnapshot
    func extractAndSaveWords(for scriptId: Int64) async throws
}

@MainActor
final class WordExtractionService: WordExtractionServicing {
    private let dbQueue: DatabaseQueue
    private let scriptRepository: ScriptRepository
    private let wordExtractor: any WordExtracting
    private let batchRepository: WordBatchRepository
    private var inFlightScripts: Set<Int64> = []

    // iOS 26.2의 MainActor deinit 런타임 오류를 우회한다. (swiftlang/swift@29245e4)
    nonisolated deinit {}

    init(
        dbQueue: DatabaseQueue,
        scriptRepository: ScriptRepository,
        wordExtractor: any WordExtracting
    ) {
        self.dbQueue = dbQueue
        self.scriptRepository = scriptRepository
        self.wordExtractor = wordExtractor
        self.batchRepository = WordBatchRepository(dbQueue: dbQueue)
    }

    func extractAndSaveWords(for scriptId: Int64) async throws {
        try Task.checkCancellation()
        guard inFlightScripts.insert(scriptId).inserted else {
            throw WordExtractionError.generationInProgress
        }
        defer { inFlightScripts.remove(scriptId) }

        let hasResult = try await batchRepository.hasResult(scriptId: scriptId)
        try Task.checkCancellation()

        guard !hasResult else {
            AppLog.ai.debug("기존 단어가 있어 추출 생략")
            return
        }

        guard let content = try await batchRepository.content(scriptId: scriptId) else {
            throw ScriptRepositoryError.notFound(message: "Script not found.")
        }
        try Task.checkCancellation()

        let words = try await wordExtractor.extractWords(from: content.text)
        try Task.checkCancellation()

        let batch = WordBatch(id: UUID().uuidString, contentVersion: content.version, words: words)
        switch try await batchRepository.apply(batch, scriptId: scriptId) {
        case .applied, .alreadyApplied, .conflict:
            return
        case .missingScript:
            throw ScriptRepositoryError.notFound(message: "Script not found.")
        case .staleContent:
            throw WordExtractionError.staleContent
        }
    }

    func fetchWords(for scriptId: Int64) async throws -> [Word] {
        try await dbQueue.read { db in
            try scriptRepository.fetchWords(forScriptId: scriptId, in: db)
        }
    }

    func fetchSnapshot(for scriptId: Int64) async throws -> WordListSnapshot {
        try await batchRepository.snapshot(scriptId: scriptId)
    }
}

enum WordExtractionError: Error {
    case staleContent
    case generationInProgress
}
