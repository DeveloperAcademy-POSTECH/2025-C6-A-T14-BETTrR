//
//  ScriptManagementServiceProtocol.swift
//  Bettr
//
//  Created by 길정수 on 11/3/25.
//

import BettrAI
import Foundation

/// 본문과 피드백 관계를 같은 DB 읽기에서 가져온 결과입니다.
struct FeedbackSnapshot {
    let script: Script
    let sentences: [Sentence]
    let summaries: [FeedbackSummary]
    let details: [FeedbackDetail]
}

typealias ScriptContentSnapshot = (script: Script, sentences: [(sentence: Sentence, chunks: [Chunk])])

/// 화면 수명이 끝나면 관찰을 명시적으로 해제합니다.
@MainActor
final class ScriptObservation {
    private var cancelAction: (() -> Void)?

    init(cancel: @escaping () -> Void) {
        cancelAction = cancel
    }

    func cancel() {
        cancelAction?()
        cancelAction = nil
    }
}

/// 홈 목록은 조회와 삭제 계약만 사용합니다.
@MainActor
protocol HomeScriptServicing {
    func fetchAllScripts() async throws -> [Script]
    func deleteScript(id: Int64) async throws
    func observeScripts(
        onChange: @escaping @MainActor ([Script]) -> Void,
        onError: @escaping @MainActor (Error) -> Void
    ) -> ScriptObservation
}

/// UI 호출은 MainActor에서 시작하며, DB 작업은 GRDB queue에 위임합니다.
@MainActor
protocol ScriptManagementServiceProtocol: HomeScriptServicing {
    // MARK: - Script Create
    /// 단일 transaction의 commit 결과를 반환합니다. 일반 저장 오류는 rollback을 뜻합니다.
    /// 호출 Task의 취소는 rollback의 증거가 아니므로, 결과를 조정해야 하는 호출부는
    /// 저장 Task를 취소하지 않고 실제 반환/오류를 관찰해야 합니다.
    func createScript(scriptData: ScriptData) async throws -> Script

    // MARK: - Script Read
    func fetchScript(id: Int64) async throws -> Script?
    // MARK: - Script Read with Relations
    func fetchScriptWithSentences(id: Int64) async throws -> (script: Script, sentences: [Sentence])
    func fetchScriptWithSentencesAndChunks(id: Int64) async throws -> (script: Script, sentences: [(sentence: Sentence, chunks: [Chunk])])
    func observeScript(
        id: Int64,
        onChange: @escaping @MainActor (ScriptContentSnapshot?) -> Void,
        onError: @escaping @MainActor (Error) -> Void
    ) -> ScriptObservation

    // MARK: - Script Update
    func updateLastViewedAt(forScriptId scriptId: Int64) async throws
    func updateScriptTitle(scriptId: Int64, newTitle: String) async throws

    // MARK: - Feedback Read
    func fetchAllFeedbackSummaries() async throws -> [FeedbackSummary]
    func fetchFeedbackSummaries(forScriptId scriptId: Int64) async throws -> [FeedbackSummary]
    func fetchFeedbackDetails(forFeedbackSummaryId feedbackSummaryId: Int64) async throws -> [FeedbackDetail]
    /// summaryId가 nil이면 이력 전체, 지정되면 해당 회차의 상세만 가져옵니다.
    func fetchFeedbackSnapshot(scriptId: Int64, summaryId: Int64?) async throws -> FeedbackSnapshot

    // MARK: - Feedback Create
    /// 재시도·재적용은 UUID와 시작 시각, 문장 배열 및 상세를 그대로 전달합니다.
    /// 같은 UUID의 내용이 다르면 기존 회차를 덮지 않고 오류를 반환합니다.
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
        feedbackDetailsData: [(
            wordDiff: WordDiff,
            originalText: String?,
            sentenceIndex: Int,
            wordIndex: Int
        )]
    ) async throws -> FeedbackSummary
}
