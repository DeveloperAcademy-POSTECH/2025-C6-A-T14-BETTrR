//
//  FeedbackHistoryViewModel.swift
//  Bettr
//
//  Created by 길정수 on 11/20/25.
//

import Foundation

@Observable
class FeedbackHistoryViewModel {
    
    // MARK: - Dependencies
    let scriptId: Int64
    let scriptService: ScriptManagementServiceProtocol
    
    // MARK: - Properties
    var feedbackHistoryData: FeedbackHistoryModel?
    private(set) var currentTitle = "Loading..."
    var isLoading = true
    var currentError: AppError? = nil
    private var loadTask: Task<Void, Never>?
    private var activeLoadID: UUID?
    
    // MARK: - Initialization
    
    init(
        scriptId: Int64,
        scriptService: ScriptManagementServiceProtocol,
    ) {
        self.scriptId = scriptId
        self.scriptService = scriptService
    }
    
    // MARK: - View Actions
    
    @MainActor
    func onAppear() {
        startLoading()
    }

    @MainActor
    func onDisappear() {
        loadTask?.cancel()
        loadTask = nil
        activeLoadID = nil
        isLoading = false
    }
    
    @MainActor
    func retryLoadData() {
        self.feedbackHistoryData = nil
        self.currentTitle = "Loading..."
        startLoading()
    }

    @MainActor
    private func startLoading() {
        loadTask?.cancel()
        let id = UUID()
        activeLoadID = id
        loadTask = Task { await loadFeedbackHistory(id: id) }
    }
    
    // MARK: - Private Methods
    
    @MainActor
    private func loadFeedbackHistory(id: UUID) async {
        guard activeLoadID == id, !Task.isCancelled else { return }
        self.isLoading = true
        self.currentError = nil
        
        let scriptId = self.scriptId
        let maxRetries = 2
        
        defer {
            if activeLoadID == id {
                activeLoadID = nil
                self.isLoading = false
            }
        }
        
        for attempt in 0...maxRetries {
            do {
                let fetchedData = try await self.scriptService.fetchFeedbackSnapshot(scriptId: scriptId, summaryId: nil)
                guard activeLoadID == id, !Task.isCancelled else { return }
                let script = fetchedData.script
                let sentences = fetchedData.sentences
                
                let scriptTitle = script.title
                let englishLines: [String] = sentences
                    .sorted { $0.orderIndex < $1.orderIndex }
                    .map { $0.englishText }
                
                let fetchedFeedbackSummaries = fetchedData.summaries
                let allFeedbackSummaries = Array(fetchedFeedbackSummaries.sorted(by: FeedbackSummary.chronological).reversed())
                
                let recentFeedbackSummaries = Array(allFeedbackSummaries.prefix(5))
                
                let allFeedbackDetails = fetchedData.details
                
                let frequentlyWrongWords = Self.calculateTopWrongWords(from: allFeedbackDetails)
                
                let feedbackCount = allFeedbackSummaries.count
                
                self.feedbackHistoryData = FeedbackHistoryModel(
                    title: scriptTitle,
                    allFeedbackSummaries: allFeedbackSummaries,
                    recentFeedbackSummaries: recentFeedbackSummaries,
                    frequentlyWrongWords: frequentlyWrongWords,
                    feedbackCount: feedbackCount,
                    scriptSentences: englishLines
                )
                
                self.currentTitle = scriptTitle
                self.currentError = nil
                return
                
            } catch {
                guard activeLoadID == id, !Task.isCancelled, !(error is CancellationError) else { return }
                let appError = error.toAppError()
                AppLog.database.error("피드백 기록 불러오기 실패")
                
                if !appError.isRetryable || attempt == maxRetries {
                    if case .dataNotFound = appError {
                        self.currentTitle = "스크립트 없음"
                    } else {
                        self.currentTitle = "스크립트 오류"
                    }
                    self.currentError = appError
                    return
                }
                
                do {
                    let delaySeconds = UInt64(pow(2, Double(attempt)))
                    try await Task.sleep(nanoseconds: delaySeconds * 1_000_000_000)
                } catch {
                    return
                }
            }
        }
    }
    
    // MARK: - Private Helpers
    
    /// FeedbackDetail에서 틀린 단어를 집계하는 헬퍼 함수
    static func calculateTopWrongWords(from details: [FeedbackDetail]) -> [WrongWordCount] {
        let incorrectWords = details.compactMap { detail -> String? in
            switch detail.wordDiff {
            case .missing(let expected):
                return expected
                    .lowercased()
                    .trimmingCharacters(in: .punctuationCharacters)
            case .replaced(let expected, _):
                return expected
                    .lowercased()
                    .trimmingCharacters(in: .punctuationCharacters)
            case .extra(let actual):
                return actual
                    .lowercased()
                    .trimmingCharacters(in: .punctuationCharacters)
            case .matched:
                return nil
            }
        }.filter { !$0.isEmpty }
        
        let wordCounts = Dictionary(incorrectWords.map { ($0, 1) }, uniquingKeysWith: +)
        
        let sortedWords = wordCounts.sorted {
            if $0.value != $1.value { return $0.value > $1.value }
            return $0.key < $1.key
        }
        
        let top5 = Array(sortedWords.prefix(5)).map { WrongWordCount(word: $0.key, count: $0.value) }
        
        return top5
    }
}
