import BettrAI
import Foundation

@MainActor
class ScriptManagementService: ScriptManagementServiceProtocol {
    private let scriptRepository: ScriptRepository

    init(scriptRepository: ScriptRepository) {
        self.scriptRepository = scriptRepository
    }

    // iOS 26.2의 MainActor deinit 런타임 오류를 우회한다. (swiftlang/swift@29245e4)
    nonisolated deinit {}

    // MARK: - Script Create
    func createScript(scriptData: ScriptData) async throws -> Script {
        try validateScriptData(scriptData)
        return try await scriptRepository.createScript(with: scriptData)
    }
    
    // MARK: - Script Read
    func fetchScript(id: Int64) async throws -> Script? {
        return try await scriptRepository.fetchScript(id: id)
    }

    func fetchAllScripts() async throws -> [Script] {
        return try await scriptRepository.fetchAllScripts()
    }

    func observeScripts(
        onChange: @escaping @MainActor ([Script]) -> Void,
        onError: @escaping @MainActor (Error) -> Void
    ) -> ScriptObservation {
        scriptRepository.observeScripts(onChange: onChange, onError: onError)
    }

    func observeScript(
        id: Int64,
        onChange: @escaping @MainActor (ScriptContentSnapshot?) -> Void,
        onError: @escaping @MainActor (Error) -> Void
    ) -> ScriptObservation {
        scriptRepository.observeScript(id: id, onChange: onChange, onError: onError)
    }
    
    // MARK: - Script Read with Relations
    func fetchScriptWithSentences(id: Int64) async throws -> (script: Script, sentences: [Sentence]) {
        try await scriptRepository.fetchScriptWithSentences(id: id)
    }

    func fetchScriptWithSentencesAndChunks(id: Int64) async throws -> (script: Script, sentences: [(sentence: Sentence, chunks: [Chunk])]) {
        try await scriptRepository.fetchScriptWithSentencesAndChunks(id: id)
    }

    // MARK: - Script Update
    func updateLastViewedAt(forScriptId scriptId: Int64) async throws {
        try await scriptRepository.updateLastViewedAt(id: scriptId, viewedAt: Date())
    }
    
    func updateScriptTitle(scriptId: Int64, newTitle: String) async throws {
        try await scriptRepository.updateScriptTitle(id: scriptId, newTitle: newTitle)
    }

    // MARK: - Script Delete
    func deleteScript(id: Int64) async throws {
        try await scriptRepository.deleteScript(id: id)
    }

    // MARK: - Feedback Read
    func fetchAllFeedbackSummaries() async throws -> [FeedbackSummary] {
        try await scriptRepository.fetchAllFeedbackSummaries()
    }
    
    func fetchFeedbackSummaries(forScriptId scriptId: Int64) async throws -> [FeedbackSummary] {
        try await scriptRepository.fetchFeedbackSummaries(forScriptId: scriptId)
    }
    
    func fetchFeedbackDetails(forFeedbackSummaryId feedbackSummaryId: Int64) async throws -> [FeedbackDetail] {
        try await scriptRepository.fetchFeedbackDetails(forFeedbackSummaryId: feedbackSummaryId)
    }

    func fetchFeedbackSnapshot(scriptId: Int64, summaryId: Int64?) async throws -> FeedbackSnapshot {
        try await scriptRepository.fetchFeedbackSnapshot(scriptId: scriptId, summaryId: summaryId)
    }

    // MARK: - Feedback Create
    func createFeedbackSummary(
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
        try await scriptRepository.createFeedbackSummaryWithDetails(
            scriptId: scriptId,
            sessionID: sessionID,
            createdAt: createdAt,
            sentences: sentences,
            accuracy: accuracy,
            missingWordCount: missingWordCount,
            addedWordCount: addedWordCount,
            replacedWordCount: replacedWordCount,
            practiceDuration: practiceDuration,
            feedbackDetailsData: feedbackDetailsData
        )
    }

    // MARK: - Private Methods (Validation)
    private func validateScriptData(_ scriptData: ScriptData) throws {
        if scriptData.sentences.isEmpty {
            throw ScriptRepositoryError.validationError(message: "A Script must contain at least one sentence.")
        }

        for sentenceData in scriptData.sentences {
            if sentenceData.chunks.isEmpty {
                throw ScriptRepositoryError.validationError(message: "A Sentence must contain at least one chunk.")
            }
        }
    }
}
