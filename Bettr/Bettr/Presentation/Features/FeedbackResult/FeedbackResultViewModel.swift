//
//  FeedbackResultViewModel.swift
//  Bettr
//
//  Created by 길정수 on 11/4/25.
//

import Foundation

@Observable
class FeedbackResultViewModel {
    
    // MARK: - UI State Properties
    var isLoading = true
    var currentError: AppError? = nil
    
    // MARK: - View-Specific Logic Properties
    var resultModel: FeedbackResultModel?
    
    // MARK: - Private Properties & Dependencies
    
    private let scriptId: Int64
    private let targetSummaryId: Int64
    private let scriptManagementService: ScriptManagementServiceProtocol
    private let processor: FeedbackResultProcessor
    private var activeLoadID: UUID?
    
    // MARK: - Initializer
    
    init(
        scriptId: Int64,
        summaryId: Int64,
        scriptManagementService: ScriptManagementServiceProtocol,
        processor: FeedbackResultProcessor = FeedbackResultProcessor()
    ) {
        self.scriptId = scriptId
        self.targetSummaryId = summaryId
        self.scriptManagementService = scriptManagementService
        self.processor = processor
    }
    
    // MARK: - Core Logic (Data Loading & Reconstruction)
    
    func loadFeedbackData() async {
        guard !Task.isCancelled else { return }
        let loadID = UUID()
        activeLoadID = loadID
        self.isLoading = true
        self.currentError = nil
        
        let maxRetries = 2
        defer {
            if activeLoadID == loadID {
                activeLoadID = nil
                self.isLoading = false
            }
        }
        
        for attempt in 0...maxRetries {
            do {
                let snapshot = try await scriptManagementService.fetchFeedbackSnapshot(
                    scriptId: scriptId, summaryId: targetSummaryId
                )
                guard activeLoadID == loadID, !Task.isCancelled else { return }
                let summaries = snapshot.summaries.sorted(by: { $0.createdAt < $1.createdAt })
                
                guard let index = summaries.firstIndex(where: { $0.id == self.targetSummaryId }),
                      let summary = summaries[safe: index] else {
                    throw AppError.dataNotFound("Summary ID \(self.targetSummaryId)에 해당하는 Summary를 찾을 수 없습니다.")
                }
                
                let calculatedFeedbackNumber = index + 1
                
                self.resultModel = self.processor.reconstructResult(
                    fromHistory: summary,
                    scriptTitle: snapshot.script.title,
                    feedbackNumber: calculatedFeedbackNumber,
                    details: snapshot.details,
                    sentences: snapshot.sentences
                )
                
                self.currentError = nil
                return
                
            } catch {
                guard activeLoadID == loadID, !Task.isCancelled, !(error is CancellationError) else { return }
                let appError = error.toAppError()
                
                if !appError.isRetryable || attempt == maxRetries {
                    self.currentError = appError
                    return
                }
                
                let delaySeconds = UInt64(pow(2, Double(attempt)))
                do {
                    try await Task.sleep(nanoseconds: delaySeconds * 1_000_000_000)
                } catch { return }
            }
        }
    }

    func cancelLoading() {
        activeLoadID = nil
        isLoading = false
    }
}
