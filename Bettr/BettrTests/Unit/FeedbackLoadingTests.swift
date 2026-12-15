import XCTest
@testable import Bettr

@MainActor
final class FeedbackLoadingTests: XCTestCase {
    // XCTest의 동기 @MainActor 호출에서는 iOS 26 런타임이 격리 객체 해제 시 중단될 수 있다.
    func test_resultUsesSavedSentenceSnapshotInsteadOfChangedCurrentText() async throws {
        let date = Date(timeIntervalSince1970: 0)
        let snapshot = String(decoding: try JSONEncoder().encode(["Old text"]), as: UTF8.self)
        let summary = FeedbackSummary(id: 1, scriptId: 1, accuracy: 0, missingWordCount: 1,
                                      addedWordCount: 0, replacedWordCount: 0, practiceDuration: 1,
                                      createdAt: date, sentenceSnapshot: snapshot)
        let detail = FeedbackDetail(feedbackSummaryId: 1, wordDiffType: "missing", wordDiffExpected: "Old",
                                    wordDiffActual: nil, originalText: "Old", sentenceIndex: 0, wordIndex: 0)
        let current = Sentence(id: 1, scriptId: 1, orderIndex: 0, englishText: "New text", koreanText: "")
        let result = FeedbackResultProcessor().reconstructResult(
            fromHistory: summary, scriptTitle: "Title", feedbackNumber: 1, details: [detail], sentences: [current]
        )
        XCTAssertEqual(result.filteredSentenceDiffs.first?.data.original, "Old text")
    }

    func test_legacyResultFallsBackToCurrentSentence() async {
        let summary = FeedbackSummary(id: 1, scriptId: 1, accuracy: 0, missingWordCount: 1,
                                      addedWordCount: 0, replacedWordCount: 0, practiceDuration: 1,
                                      createdAt: Date(timeIntervalSince1970: 0))
        let detail = FeedbackDetail(feedbackSummaryId: 1, wordDiffType: "missing", wordDiffExpected: "Old",
                                    wordDiffActual: nil, originalText: "Old", sentenceIndex: 0, wordIndex: 0)
        let current = Sentence(id: 1, scriptId: 1, orderIndex: 0, englishText: "Current text", koreanText: "")
        let result = FeedbackResultProcessor().reconstructResult(
            fromHistory: summary, scriptTitle: "Title", feedbackNumber: 1, details: [detail], sentences: [current]
        )
        XCTAssertEqual(result.filteredSentenceDiffs.first?.data.original, "Current text")
    }

    func test_chronologicalUsesTimeBeforeSessionID() async {
        let early = FeedbackSummary(id: 10, scriptId: 1, accuracy: 0.5, missingWordCount: 0,
                                    addedWordCount: 0, replacedWordCount: 0, practiceDuration: 1,
                                    createdAt: Date(timeIntervalSince1970: 1), sessionID: "z")
        let late = FeedbackSummary(id: 1, scriptId: 1, accuracy: 0.9, missingWordCount: 0,
                                   addedWordCount: 0, replacedWordCount: 0, practiceDuration: 1,
                                   createdAt: Date(timeIntervalSince1970: 2), sessionID: "a")
        XCTAssertEqual([late, early].sorted(by: FeedbackSummary.chronological).map(\.id), [10, 1])
        XCTAssertEqual(ScoreTrendViewModel(summaries: [late, early]).chartData.map(\.score), [50, 90])
    }

    func test_topWrongWordsBreaksTiesBeforeTruncating() {
        let details = ["f", "e", "d", "c", "b", "a"].map { word in
            FeedbackDetail(feedbackSummaryId: 1, wordDiffType: "missing", wordDiffExpected: word,
                           wordDiffActual: nil, originalText: word, sentenceIndex: 0, wordIndex: 0)
        }
        let words = FeedbackHistoryViewModel.calculateTopWrongWords(from: details)
        XCTAssertEqual(words.map(\.word), ["a", "b", "c", "d", "e"])
        XCTAssertEqual(words.map(\.count), [1, 1, 1, 1, 1])
    }
    func test_historyIgnoresSupersededAndCancelledSnapshot() async {
        let storage = FakeMemorizationStorage()
        let model = FeedbackHistoryViewModel(scriptId: 1, scriptService: storage)
        model.onAppear()
        await flush()
        model.retryLoadData()
        await flush()
        XCTAssertEqual(storage.feedbackRequests.count, 2)
        XCTAssertNil(storage.feedbackRequests[0].1)
        storage.completeFeedback(1, title: "New")
        await flush()
        storage.completeFeedback(0, title: "Old")
        await flush()
        XCTAssertEqual(model.feedbackHistoryData?.title, "New")
        model.onAppear()
        await flush()
        model.onDisappear()
        storage.completeFeedback(2, title: "Late")
        await flush()
        XCTAssertEqual(model.feedbackHistoryData?.title, "New")
        XCTAssertFalse(model.isLoading)
    }

    func test_resultIgnoresSupersededAndCancelledSnapshot() async {
        let storage = FakeMemorizationStorage()
        let model = FeedbackResultViewModel(scriptId: 1, summaryId: 42, scriptManagementService: storage)
        let first = Task { await model.loadFeedbackData() }
        await flush()
        let second = Task { await model.loadFeedbackData() }
        await flush()
        XCTAssertEqual(storage.feedbackRequests.count, 2)
        XCTAssertEqual(storage.feedbackRequests[0].1, 42)
        storage.completeFeedback(1, title: "New")
        await second.value
        storage.completeFeedback(0, title: "Old")
        await first.value
        XCTAssertEqual(model.resultModel?.scriptTitle, "New")
        let late = Task { await model.loadFeedbackData() }
        await flush()
        model.cancelLoading()
        storage.completeFeedback(2, title: "Late")
        await late.value
        XCTAssertEqual(model.resultModel?.scriptTitle, "New")
        XCTAssertFalse(model.isLoading)
    }
}
