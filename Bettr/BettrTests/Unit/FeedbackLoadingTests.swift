import XCTest
@testable import Bettr

@MainActor
final class FeedbackLoadingTests: XCTestCase {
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
