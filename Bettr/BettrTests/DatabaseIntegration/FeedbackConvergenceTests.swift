import BettrAI
import Foundation
import GRDB
import Observation
import XCTest
@testable import Bettr

@MainActor
final class FeedbackConvergenceTests: XCTestCase {
    func test_oppositeApplicationOrderProducesSameHistoryChartAndWordStatistics() async throws {
        let first = try makeStore()
        let second = try makeStore()
        let scriptData = ScriptData(title: "Script", sentences: [
            SentenceData(orderIndex: 0, englishText: "Alpha beta", koreanText: "", chunks: [
                ChunkData(orderIndex: 0, englishText: "Alpha beta", koreanText: "")
            ])
        ])
        let firstScript = try await first.createScript(scriptData: scriptData)
        _ = try await second.createScript(scriptData: scriptData)
        let secondScript = try await second.createScript(scriptData: scriptData)
        let firstID = try XCTUnwrap(firstScript.id)
        let secondID = try XCTUnwrap(secondScript.id)
        let ids = ["00000000-0000-0000-0000-000000000001", "00000000-0000-0000-0000-000000000002"]
        let date = Date(timeIntervalSince1970: 1_700_000_000)

        func apply(_ service: ScriptManagementService, scriptID: Int64, index: Int) async throws {
            let word = index == 0 ? "beta" : "alpha"
            _ = try await service.createFeedbackSummary(
                scriptId: scriptID, sessionID: ids[index], createdAt: date, sentences: ["Alpha beta"],
                accuracy: index == 0 ? 0.25 : 0.75, missingWordCount: 1, addedWordCount: 0,
                replacedWordCount: 0, practiceDuration: 1,
                feedbackDetailsData: [(.missing(expected: word), word, 0, index)]
            )
        }
        try await apply(first, scriptID: firstID, index: 0)
        try await apply(first, scriptID: firstID, index: 1)
        try await apply(second, scriptID: secondID, index: 1)
        try await apply(second, scriptID: secondID, index: 0)
        try await apply(second, scriptID: secondID, index: 0)

        let a = try await first.fetchFeedbackSnapshot(scriptId: firstID, summaryId: nil)
        let b = try await second.fetchFeedbackSnapshot(scriptId: secondID, summaryId: nil)
        XCTAssertEqual(a.summaries.count, 2)
        XCTAssertEqual(b.summaries.count, 2)
        let orderA = a.summaries.sorted(by: FeedbackSummary.chronological)
        let orderB = b.summaries.sorted(by: FeedbackSummary.chronological)
        XCTAssertEqual(orderA.map(\.sessionID), ids)
        XCTAssertEqual(orderB.map(\.sessionID), ids)
        XCTAssertNotEqual(orderA.map(\.id), orderB.map(\.id))
        let historyA = FeedbackHistoryViewModel(scriptId: firstID, scriptService: first)
        let historyB = FeedbackHistoryViewModel(scriptId: secondID, scriptService: second)
        let loadedA = expectation(description: "first history loaded")
        let loadedB = expectation(description: "second history loaded")
        withObservationTracking { _ = historyA.feedbackHistoryData } onChange: { loadedA.fulfill() }
        withObservationTracking { _ = historyB.feedbackHistoryData } onChange: { loadedB.fulfill() }
        historyA.onAppear()
        historyB.onAppear()
        await fulfillment(of: [loadedA, loadedB], timeout: 2)
        XCTAssertEqual(historyA.feedbackHistoryData?.allFeedbackSummaries.map(\.sessionID), Array(ids.reversed()))
        XCTAssertEqual(historyB.feedbackHistoryData?.allFeedbackSummaries.map(\.sessionID), Array(ids.reversed()))
        historyA.onDisappear()
        historyB.onDisappear()
        let chartA = ScoreTrendViewModel(summaries: a.summaries)
        let chartB = ScoreTrendViewModel(summaries: b.summaries)
        XCTAssertEqual(chartA.chartData.map(\.score), [25, 75])
        XCTAssertEqual(chartB.chartData.map(\.score), [25, 75])
        let wordsA = FeedbackHistoryViewModel.calculateTopWrongWords(from: a.details)
        let wordsB = FeedbackHistoryViewModel.calculateTopWrongWords(from: b.details)
        XCTAssertEqual(wordsA, wordsB)
        XCTAssertEqual(wordsA.map(\.word), ["alpha", "beta"])

        let summaryA = try XCTUnwrap(orderA[1].id)
        let summaryB = try XCTUnwrap(orderB[1].id)
        let resultA = FeedbackResultViewModel(scriptId: firstID, summaryId: summaryA, scriptManagementService: first)
        let resultB = FeedbackResultViewModel(scriptId: secondID, summaryId: summaryB, scriptManagementService: second)
        await resultA.loadFeedbackData()
        await resultB.loadFeedbackData()
        XCTAssertEqual(resultA.resultModel?.feedbackNumber, 2)
        XCTAssertEqual(resultB.resultModel?.feedbackNumber, 2)
    }

    private func makeStore() throws -> ScriptManagementService {
        let queue = try DatabaseQueue()
        try AppDatabaseMigrator.migrate(queue)
        return ScriptManagementService(scriptRepository: ScriptRepository(dbQueue: queue))
    }
}
