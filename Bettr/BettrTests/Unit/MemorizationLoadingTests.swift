import BettrAI
import Observation
import XCTest
@testable import Bettr

@MainActor
final class MemorizationLoadingTests: XCTestCase {
    private var storage: FakeMemorizationStorage!
    private var model: MemorizationViewModel!

    override func setUp() {
        super.setUp()
        storage = FakeMemorizationStorage()
        model = MemorizationViewModel(
            scriptId: 1,
            scriptTitle: "Title",
            scriptService: storage,
            audioService: FakeAudioPlayback()
        )
    }

    func test_onAppear_whenFetchSucceeds_thenShowsScript() async {
        model.onAppear()
        await flush()
        XCTAssertTrue(model.isLoadingScript)

        storage.complete(0, title: "Title", sentenceTexts: ["Hello."])
        await flush()

        XCTAssertFalse(model.isLoadingScript)
        XCTAssertNil(model.currentError)
        XCTAssertEqual(model.scriptData?.sentences.map(\.englishText), ["Hello."])
    }

    func test_onDisappear_whenResultArrivesLate_thenIgnoresResult() async {
        model.onAppear()
        await flush()

        model.onDisappear()
        XCTAssertFalse(model.isLoadingScript)

        storage.complete(0, title: "Late", sentenceTexts: ["Late."])
        await flush()

        XCTAssertNil(model.scriptData)
        XCTAssertEqual(model.currentTitle, "Title")
        XCTAssertFalse(model.isLoadingScript)
    }

    func test_onDisappear_whenFailureArrivesLate_thenIgnoresError() async {
        model.onAppear()
        await flush()

        model.onDisappear()
        storage.fail(0, error: ScriptRepositoryError.notFound(message: "gone"))
        await flush()

        XCTAssertNil(model.currentError)
        XCTAssertEqual(model.currentTitle, "Title")
    }

    func test_reappear_whenPreviousLoadFinishesAfterNewOne_thenKeepsNewResult() async {
        model.onAppear()
        await flush()
        model.onDisappear()
        model.onAppear()
        await flush()
        XCTAssertEqual(storage.fetchCount, 2)

        storage.complete(1, title: "Title", sentenceTexts: ["New."])
        await flush()
        storage.complete(0, title: "Title", sentenceTexts: ["Old."])
        await flush()

        XCTAssertEqual(model.scriptData?.sentences.map(\.englishText), ["New."])
        XCTAssertFalse(model.isLoadingScript)
    }

    func test_retry_whenSupersedesPendingLoad_thenOldResultDoesNotOverrideNewOne() async {
        model.startLoading()
        await flush()
        model.startLoading()
        await flush()
        XCTAssertEqual(storage.fetchCount, 2)

        storage.complete(0, title: "Title", sentenceTexts: ["Old."])
        await flush()
        XCTAssertNil(model.scriptData, "대체된 요청의 결과는 반영하지 않는다")
        XCTAssertTrue(model.isLoadingScript)

        storage.complete(1, title: "Title", sentenceTexts: ["New."])
        await flush()
        XCTAssertEqual(model.scriptData?.sentences.map(\.englishText), ["New."])
        XCTAssertFalse(model.isLoadingScript)
    }

    func test_onDisappear_whenWaitingToRetry_thenStopsWithoutFetchingAgain() async {
        model.onAppear()
        await flush()
        storage.fail(0, error: ScriptRepositoryError.databaseError(message: "temporary"))
        await flush()
        XCTAssertEqual(storage.fetchCount, 1, "재시도 대기 중")

        model.onDisappear()
        await flush()

        XCTAssertEqual(storage.fetchCount, 1)
        XCTAssertNil(model.currentError)
        XCTAssertFalse(model.isLoadingScript)
    }

    func test_load_whenNotFound_thenShowsErrorWithoutRetry() async {
        let fetchStarted = expectation(description: "스크립트 조회 시작")
        storage.onFetchStarted = { fetchStarted.fulfill() }
        model.onAppear()
        await fulfillment(of: [fetchStarted], timeout: 2)

        let loadingFinished = expectation(description: "스크립트 로딩 종료")
        withObservationTracking {
            _ = model.isLoadingScript
        } onChange: {
            Task { @MainActor in loadingFinished.fulfill() }
        }
        storage.fail(0, error: ScriptRepositoryError.notFound(message: "missing"))
        await fulfillment(of: [loadingFinished], timeout: 2)

        XCTAssertEqual(storage.fetchCount, 1)
        XCTAssertNotNil(model.currentError)
        XCTAssertFalse(model.isLoadingScript)
        XCTAssertTrue(storage.viewedScriptIDs.isEmpty)
        XCTAssertTrue(storage.submittedTitles.isEmpty)
    }

    func test_load_whenTitleChangesInStorage_thenDisplaysItWithoutWritingTitle() async {
        model.onAppear()
        await flush()
        storage.complete(0, title: "Updated elsewhere", sentenceTexts: ["Hello."])
        await flush()

        XCTAssertEqual(model.currentTitle, "Updated elsewhere")
        XCTAssertTrue(storage.submittedTitles.isEmpty)
    }

    func test_reloadAndReturnToSameScreen_thenRecordsOnlyOneVisit() async {
        model.onAppear()
        await flush()
        storage.complete(0, title: "Title", sentenceTexts: ["Hello."])
        await flush()

        model.startLoading()
        await flush()
        storage.complete(1, title: "Title", sentenceTexts: ["Hello."])
        await flush()

        model.onDisappear()
        model.onAppear()
        await flush()
        storage.complete(2, title: "Title", sentenceTexts: ["Hello."])
        await flush()

        XCTAssertEqual(storage.viewedScriptIDs, [1])
    }

    func test_startLoadingWithoutOpeningScreen_thenDoesNotRecordVisit() async {
        model.startLoading()
        await flush()
        storage.complete(0, title: "Title", sentenceTexts: ["Hello."])
        await flush()

        XCTAssertTrue(storage.viewedScriptIDs.isEmpty)
    }

    func test_saveTitle_whenWriteFails_thenRetainsDraftAndRetriesSameTitle() async throws {
        model.onAppear()
        await flush()
        storage.complete(0, title: "Title", sentenceTexts: ["Hello."])
        await flush()

        storage.titleSaveError = ScriptRepositoryError.databaseError(message: "temporary")
        await model.saveTitle("New title")

        XCTAssertEqual(model.currentTitle, "Title")
        XCTAssertEqual(model.failedTitleDraft, "New title")
        XCTAssertTrue(model.showsTitleSaveError)

        storage.titleSaveError = nil
        let draft = try XCTUnwrap(model.failedTitleDraft)
        await model.saveTitle(draft)

        XCTAssertEqual(storage.submittedTitles, ["New title", "New title"])
        XCTAssertEqual(model.currentTitle, "New title")
        XCTAssertEqual(model.scriptData?.title, "New title")
        XCTAssertNil(model.failedTitleDraft)
    }

    func test_reloadStartedBeforeTitleCommit_thenKeepsSavedTitle() async {
        model.onAppear()
        await flush()
        storage.complete(0, title: "Original", sentenceTexts: ["Hello."])
        await flush()

        model.startLoading()
        await flush()
        await model.saveTitle("Renamed")
        storage.complete(1, title: "Original", sentenceTexts: ["Hello."])
        await flush()

        XCTAssertEqual(model.currentTitle, "Renamed")
        XCTAssertEqual(model.scriptData?.title, "Renamed")
    }

    func test_observationSupersedesPendingLoad_andIgnoresLateResult() async {
        model.onAppear()
        await flush()
        storage.emit(0, title: "Updated", sentenceTexts: ["New"])
        await flush()
        storage.complete(0, title: "Stale", sentenceTexts: ["Old"])
        await flush()
        XCTAssertEqual(model.currentTitle, "Updated")
        XCTAssertEqual(model.scriptData?.sentences.map(\.englishText), ["New"])
        XCTAssertEqual(storage.viewedScriptIDs, [1])
    }

    func test_deletionStopsPlaybackAndLateLoadCannotRestoreScript() async {
        let audio = FakeAudioPlayback()
        model = MemorizationViewModel(scriptId: 1, scriptTitle: "Title", scriptService: storage, audioService: audio)
        model.onAppear()
        await flush()
        storage.emit(0, title: "Title", sentenceTexts: ["New"])
        await flush()
        model.togglePlayStop()
        XCTAssertTrue(audio.isPlaybackActive)
        model.startLoading()
        await flush()
        storage.emitDeletion(1)
        storage.complete(0, title: "Old", sentenceTexts: ["Old"])
        storage.complete(1, title: "Old", sentenceTexts: ["Old"])
        await flush()
        XCTAssertTrue(model.scriptWasDeleted)
        XCTAssertNil(model.scriptData)
        XCTAssertFalse(audio.isPlaybackActive)
        XCTAssertGreaterThan(audio.stopCount, 0)
    }

    func test_disappearCancelsObservationAndIgnoresLateDeletion() async {
        model.onAppear()
        await flush()
        model.onDisappear()
        storage.emitDeletion(0)
        storage.complete(0, title: "Late", sentenceTexts: ["Late"])
        await flush()
        XCTAssertEqual(storage.cancelledObservations, [0])
        XCTAssertFalse(model.scriptWasDeleted)
        XCTAssertNil(model.scriptData)
    }

    func test_feedbackModalKeepsObservationSoDeletionIsHandled() async {
        model.onAppear()
        await flush()
        storage.emit(0, title: "Title", sentenceTexts: ["Hello"])
        model.presentFeedbackModal()
        model.onDisappear(keepObserving: true)
        storage.emitDeletion(0)
        storage.complete(0, title: "Stale", sentenceTexts: ["Old"])
        await flush()
        XCTAssertTrue(model.scriptWasDeleted)
        XCTAssertFalse(model.uiState.showFeedbackModal)
        XCTAssertNil(model.scriptData)
        model.onDisappear()
        XCTAssertEqual(storage.cancelledObservations, [0])
    }

    func test_observationUpdatesTitleWhileEditingWithoutEndingEditing() async {
        model.onAppear()
        await flush()
        storage.emit(0, title: "Original", sentenceTexts: ["Hello"])
        model.uiState.isTitleEditing = true
        storage.emit(0, title: "Remote", sentenceTexts: ["Hello"])
        XCTAssertTrue(model.uiState.isTitleEditing)
        XCTAssertEqual(model.currentTitle, "Remote")
        storage.complete(0, title: "Stale", sentenceTexts: ["Old"])
        await flush()
    }

    func test_observationFromBeforeTitleSaveCannotOverrideSavedTitle() async {
        model.onAppear()
        await flush()
        storage.emit(0, title: "Original", sentenceTexts: ["Hello"])
        await model.saveTitle("Saved")
        storage.emit(0, title: "Stale", sentenceTexts: ["Hello"])
        XCTAssertEqual(model.currentTitle, "Saved")
        storage.emit(1, title: "Saved", sentenceTexts: ["Hello"])
        storage.complete(0, title: "Stale", sentenceTexts: ["Old"])
        await flush()
        XCTAssertEqual(model.currentTitle, "Saved")
        XCTAssertEqual(model.scriptData?.title, "Saved")
    }

    func test_observedContentChangeStopsPlaybackAndClearsHiddenState() async {
        let audio = FakeAudioPlayback()
        model = MemorizationViewModel(scriptId: 1, scriptTitle: "Title", scriptService: storage, audioService: audio)
        model.onAppear()
        await flush()
        storage.emit(0, title: "Title", sentenceTexts: ["Before"])
        model.handleSentenceTap(sentence: model.scriptData!.sentences[0])
        XCTAssertTrue(model.isSentenceHidden(0))
        model.togglePlayStop()
        storage.emit(0, title: "Title", sentenceTexts: ["After"])
        XCTAssertFalse(audio.isPlaybackActive)
        XCTAssertFalse(model.isSentenceHidden(0))
        XCTAssertEqual(model.scriptData?.sentences.first?.englishText, "After")
        storage.complete(0, title: "Stale", sentenceTexts: ["Before"])
        await flush()
    }

    func test_retryRestartsObservationAfterObservationFailure() async {
        model.onAppear()
        await flush()
        storage.emit(0, title: "Title", sentenceTexts: ["Before"])
        storage.observationErrors[0](ScriptRepositoryError.databaseError(message: "temporary"))
        XCTAssertNotNil(model.currentError)
        model.startLoading(observe: true)
        await flush()
        XCTAssertEqual(storage.observations.count, 2)
        storage.emit(1, title: "Updated", sentenceTexts: ["After"])
        storage.complete(0, title: "Stale", sentenceTexts: ["Before"])
        storage.complete(1, title: "Stale", sentenceTexts: ["Before"])
        await flush()
        XCTAssertNil(model.currentError)
        XCTAssertEqual(model.scriptData?.sentences.first?.englishText, "After")
    }
}
