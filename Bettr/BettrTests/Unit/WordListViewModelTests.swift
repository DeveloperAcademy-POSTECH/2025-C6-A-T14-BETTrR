import BettrAI
import XCTest
@testable import Bettr

@MainActor
final class WordListViewModelTests: XCTestCase {
    func test_load_whenCachedWordsExist_thenSkipsExtraction() async {
        let fake = FakeWordService()
        fake.words = Self.words
        fake.hasResult = true
        let model = WordListViewModel(scriptId: 1, wordExtractionService: fake)
        await model.loadWords()
        XCTAssertEqual(model.words.map(\.lemma), ["challenge"])
        XCTAssertEqual(fake.extractions, 0)
        XCTAssertFalse(model.isLoading)
        XCTAssertNil(model.errorMessage)
    }

    func test_load_whenExtractionSucceeds_thenLoadsSavedWords() async {
        let fake = FakeWordService()
        fake.extractedWords = Self.words
        let model = WordListViewModel(scriptId: 1, wordExtractionService: fake)
        await model.loadWords()
        XCTAssertEqual(model.words.map(\.lemma), ["challenge"])
        XCTAssertEqual(fake.extractions, 1)
        XCTAssertFalse(model.isLoading)
        XCTAssertNil(model.errorMessage)
    }

    func test_load_whenAIFails_thenKeepsFailureVisibleAndRetryClearsIt() async {
        let fake = FakeWordService()
        fake.failure = AIError.rateLimited
        let model = WordListViewModel(scriptId: 1, wordExtractionService: fake)
        await model.loadWords()
        XCTAssertEqual(model.errorMessage, AIError.rateLimited.errorDescription)
        XCTAssertTrue(model.words.isEmpty)
        XCTAssertFalse(model.isLoading)

        fake.failure = nil
        fake.extractedWords = Self.words
        await model.loadWords()
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.words.count, 1)
        XCTAssertEqual(fake.extractions, 2)
    }

    func test_load_whenDBFails_thenKeepsFailureVisibleInsteadOfEmptySuccess() async {
        let fake = FakeWordService()
        fake.failure = DatabaseFailure()
        let model = WordListViewModel(scriptId: 1, wordExtractionService: fake)
        await model.loadWords()
        XCTAssertNotNil(model.errorMessage)
        XCTAssertTrue(model.words.isEmpty)
        XCTAssertFalse(model.isLoading)
    }

    func test_load_whenDBReadFails_thenDoesNotStartAI() async {
        let fake = FakeWordService()
        fake.readFailure = DatabaseFailure()
        let model = WordListViewModel(scriptId: 1, wordExtractionService: fake)
        await model.loadWords()
        XCTAssertNotNil(model.errorMessage)
        XCTAssertEqual(fake.extractions, 0)
        XCTAssertFalse(model.isLoading)
    }

    func test_load_whenCancelled_thenDoesNotShowFailure() async {
        for failure: Error in [AIError.cancelled, CancellationError()] {
            let fake = FakeWordService()
            fake.failure = failure
            let model = WordListViewModel(scriptId: 1, wordExtractionService: fake)
            await model.loadWords()
            XCTAssertNil(model.errorMessage)
            XCTAssertTrue(model.words.isEmpty)
            XCTAssertFalse(model.isLoading)
        }
    }

    func test_load_whenCancelledDuringRead_thenDiscardsLateWords() async {
        let fake = FakeWordService()
        fake.words = Self.words
        fake.hasResult = true
        fake.beforeFetch = { withUnsafeCurrentTask { $0?.cancel() } }
        let model = WordListViewModel(scriptId: 1, wordExtractionService: fake)
        await Task { await model.loadWords() }.value
        XCTAssertTrue(model.words.isEmpty)
        XCTAssertNil(model.errorMessage)
        XCTAssertFalse(model.isLoading)
        XCTAssertEqual(fake.extractions, 0)
    }

    func test_load_whenReturningBeforeCancelledReadFinishes_thenNewLoadSurvivesLateResult() async {
        let fake = FakeWordService()
        fake.words = Self.words
        fake.hasResult = true
        fake.suspendFirstFetch = true
        let model = WordListViewModel(scriptId: 1, wordExtractionService: fake)
        let oldTask = Task { await model.loadWords() }
        await fake.waitUntilSuspended()
        oldTask.cancel()
        model.cancelLoading()

        await model.loadWords()
        XCTAssertEqual(model.words.count, 1)
        fake.finishFirstFetch()
        await oldTask.value
        XCTAssertEqual(model.words.count, 1)
        XCTAssertFalse(model.isLoading)
        XCTAssertNil(model.errorMessage)
    }

    func test_load_whenNoResult_thenAutomaticallyExtracts() async {
        let fake = FakeWordService()
        let model = WordListViewModel(scriptId: 1, wordExtractionService: fake)
        await model.loadWords()
        XCTAssertEqual(fake.extractions, 1)
        XCTAssertFalse(model.isLoading)
    }

    func test_load_whenEmptyResult_thenDoesNotCallAI() async {
        let fake = FakeWordService()
        fake.hasResult = true
        let model = WordListViewModel(scriptId: 1, wordExtractionService: fake)
        await model.loadWords()
        XCTAssertTrue(model.words.isEmpty)
        XCTAssertEqual(fake.extractions, 0)
    }

    func test_load_whenEmptySuccess_thenRemainsCompletedOnReload() async {
        let fake = FakeWordService()
        let model = WordListViewModel(scriptId: 1, wordExtractionService: fake)
        await model.loadWords()
        await model.loadWords()
        XCTAssertEqual(fake.extractions, 1)
        XCTAssertNil(model.errorMessage)
    }

    func test_load_whenSubsequentReadFails_thenRetryDoesNotRegenerate() async {
        let fake = FakeWordService()
        fake.extractedWords = Self.words
        fake.readFailureAfterFetchCount = 1
        let model = WordListViewModel(scriptId: 1, wordExtractionService: fake)
        await model.loadWords()
        XCTAssertNotNil(model.errorMessage)
        fake.readFailureAfterFetchCount = nil
        await model.loadWords()
        XCTAssertEqual(fake.extractions, 1)
        XCTAssertEqual(model.words.map(\.lemma), ["challenge"])
    }

    func test_load_whenInProgress_thenIgnoresDuplicate() async {
        let fake = FakeWordService()
        fake.suspendExtraction = true
        let model = WordListViewModel(scriptId: 1, wordExtractionService: fake)
        let task = Task { await model.loadWords() }
        await fake.waitUntilExtractionSuspended()
        XCTAssertTrue(model.isLoading)
        await model.loadWords()
        XCTAssertEqual(fake.extractions, 1)
        fake.finishExtraction()
        await task.value
        XCTAssertFalse(model.isLoading)
    }

    func test_load_whenAnotherScreenIsGenerating_thenShowsRetryError() async {
        let fake = FakeWordService()
        fake.failure = WordExtractionError.generationInProgress
        let model = WordListViewModel(scriptId: 1, wordExtractionService: fake)
        await model.loadWords()
        XCTAssertEqual(model.errorMessage, "단어 목록을 불러오지 못했습니다. 다시 시도해 주세요.")
    }

    private static let words = [Word(scriptId: 1, lemma: "challenge", pos: "명", meaning: "도전", orderIndex: 0)]
}

private struct DatabaseFailure: Error {}

@MainActor
private final class FakeWordService: WordExtractionServicing {
    var words: [Word] = []
    var extractedWords: [Word] = []
    var hasResult = false
    var failure: Error?
    var readFailure: Error?
    var readFailureAfterFetchCount: Int?
    var extractions = 0
    var beforeFetch: (() -> Void)?
    var suspendFirstFetch = false
    var suspendExtraction = false
    private var fetchCount = 0
    private var firstFetch: CheckedContinuation<WordListSnapshot, Never>?
    private var suspended: CheckedContinuation<Void, Never>?
    private var extraction: CheckedContinuation<Void, Never>?
    private var extractionStarted: CheckedContinuation<Void, Never>?

    func fetchSnapshot(for scriptId: Int64) async throws -> WordListSnapshot {
        beforeFetch?()
        fetchCount += 1
        if suspendFirstFetch && fetchCount == 1 {
            return await withCheckedContinuation { continuation in
                firstFetch = continuation
                suspended?.resume()
                suspended = nil
            }
        }
        if let readFailure { throw readFailure }
        if let count = readFailureAfterFetchCount, fetchCount > count { throw DatabaseFailure() }
        return hasResult ? .available(words) : .missing
    }

    func waitUntilSuspended() async {
        if firstFetch != nil { return }
        await withCheckedContinuation { suspended = $0 }
    }

    func finishFirstFetch() {
        firstFetch?.resume(returning: hasResult ? .available(words) : .missing)
        firstFetch = nil
    }

    func extractAndSaveWords(for scriptId: Int64) async throws {
        extractions += 1
        if suspendExtraction {
            await withCheckedContinuation { continuation in
                extraction = continuation
                extractionStarted?.resume()
                extractionStarted = nil
            }
        }
        if let failure { throw failure }
        words = extractedWords
        hasResult = true
    }

    func waitUntilExtractionSuspended() async {
        if extraction != nil { return }
        await withCheckedContinuation { extractionStarted = $0 }
    }

    func finishExtraction() {
        extraction?.resume()
        extraction = nil
    }
}
