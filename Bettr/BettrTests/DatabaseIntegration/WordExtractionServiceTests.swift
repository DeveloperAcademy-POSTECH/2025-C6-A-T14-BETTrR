import BettrAI
import GRDB
import XCTest
@testable import Bettr

@MainActor
final class WordExtractionServiceTests: XCTestCase {
    func test_extractAndSaveWords_whenExtractionSucceeds_thenPersistsWordsInOrder() async throws {
        let context = try await makeContext(
            words: [
                WordData(lemma: "encounter", pos: "동", meaning: "마주치다"),
                WordData(lemma: "challenge", pos: "명", meaning: "도전")
            ]
        )

        try await context.service.extractAndSaveWords(for: context.scriptId)
        let words = try await context.service.fetchWords(for: context.scriptId)

        XCTAssertEqual(context.extractor.callCount, 1)
        XCTAssertEqual(words.map(\.lemma), ["encounter", "challenge"])
        XCTAssertEqual(words.map(\.orderIndex), [0, 1])
    }

    func test_extractAndSaveWords_whenWordsAlreadyExist_thenBypassesAIExtraction() async throws {
        let context = try await makeContext(words: [
            WordData(lemma: "unused", pos: "형", meaning: "쓰지 않음")
        ])
        try await insertWord(
            Word(scriptId: context.scriptId, lemma: "cached", pos: "형", meaning: "저장됨", orderIndex: 0),
            context: context
        )

        try await context.service.extractAndSaveWords(for: context.scriptId)
        let words = try await context.service.fetchWords(for: context.scriptId)

        XCTAssertEqual(context.extractor.callCount, 0)
        XCTAssertEqual(words.map(\.lemma), ["cached"])
    }

    func test_extractAndSaveWords_whenAIThrowsTerminalError_thenPropagatesWithoutSaving() async throws {
        let context = try await makeContext(error: AIError.authentication)

        do {
            try await context.service.extractAndSaveWords(for: context.scriptId)
            XCTFail("Expected authentication error")
        } catch let error as AIError {
            XCTAssertEqual(error, .authentication)
        }

        let words = try await context.service.fetchWords(for: context.scriptId)
        XCTAssertEqual(context.extractor.callCount, 1)
        XCTAssertTrue(words.isEmpty)
    }

    func test_extractAndSaveWords_whenWordInsertFails_thenRollsBackWithoutRetryingAI() async throws {
        let context = try await makeContext(
            words: [
                WordData(lemma: "encounter", pos: "동", meaning: "마주치다"),
                WordData(lemma: "challenge", pos: "명", meaning: "도전")
            ]
        )
        try await context.dbQueue.write { db in
            try db.execute(sql: """
                CREATE TRIGGER fail_second_word
                BEFORE INSERT ON word
                WHEN NEW.orderIndex = 1
                BEGIN
                    SELECT RAISE(ABORT, 'forced word insert failure');
                END
                """)
        }

        do {
            try await context.service.extractAndSaveWords(for: context.scriptId)
            XCTFail("Expected word insert failure")
        } catch {
            XCTAssertTrue(error is DatabaseError, "Persistence failure must retain its storage error type")
        }

        let words = try await context.service.fetchWords(for: context.scriptId)
        XCTAssertEqual(context.extractor.callCount, 1)
        XCTAssertTrue(words.isEmpty)
    }

    func test_extractAndSaveWords_whenCancelledAfterExtractorReturns_thenDoesNotSaveLateSuccess() async throws {
        let context = try await makeContext(words: [
            WordData(lemma: "late", pos: "형", meaning: "늦은")
        ])
        var task: Task<Void, Error>!
        context.extractor.onExtract = {
            task.cancel()
        }

        task = Task {
            try await context.service.extractAndSaveWords(for: context.scriptId)
        }

        do {
            try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {
            // Expected from the service cancellation checkpoint after extraction.
        } catch AIError.cancelled {
            // Also acceptable if the extractor boundary observes cancellation first.
        }

        let words = try await context.service.fetchWords(for: context.scriptId)
        XCTAssertEqual(context.extractor.callCount, 1)
        XCTAssertTrue(words.isEmpty)
    }

    func test_extractAndSaveWords_whenWordsArriveDuringExtraction_thenPreservesThem() async throws {
        let context = try await makeContext(words: [WordData(lemma: "late", pos: "형", meaning: "늦음")])
        context.extractor.suspend = true
        let started = expectation(description: "AI 요청 시작")
        context.extractor.started = started
        let extraction = Task { try await context.service.extractAndSaveWords(for: context.scriptId) }
        defer { extraction.cancel(); context.extractor.resume() }
        await fulfillment(of: [started], timeout: 2)
        guard context.extractor.isSuspended else { return }

        XCTAssertEqual(context.extractor.inputs, ["I encountered an enormous challenge."])
        try await insertWord(
            Word(scriptId: context.scriptId, lemma: "existing", pos: "명", meaning: "기존", orderIndex: 0),
            context: context
        )
        context.extractor.resume()
        try await extraction.value

        let savedWords = try await context.service.fetchWords(for: context.scriptId)
        XCTAssertEqual(context.extractor.callCount, 1)
        XCTAssertEqual(savedWords.map(\.lemma), ["existing"])
    }

    func test_extractAndSaveWords_whenContentChangesDuringExtraction_thenRejectsLateResult() async throws {
        let context = try await makeContext(words: [WordData(lemma: "late", pos: "형", meaning: "늦음")])
        context.extractor.suspend = true
        let started = expectation(description: "AI 요청 시작")
        context.extractor.started = started
        let extraction = Task { try await context.service.extractAndSaveWords(for: context.scriptId) }
        defer { extraction.cancel(); context.extractor.resume() }
        await fulfillment(of: [started], timeout: 2)
        guard context.extractor.isSuspended else { return }
        XCTAssertEqual(context.extractor.inputs, ["I encountered an enormous challenge."])
        try await context.dbQueue.write { db in
            try db.execute(sql: "UPDATE sentence SET englishText = 'Changed' WHERE scriptId = ?", arguments: [context.scriptId])
        }
        context.extractor.resume()
        do {
            try await extraction.value
            XCTFail("Expected stale content")
        } catch WordExtractionError.staleContent {}
        let savedWords = try await context.service.fetchWords(for: context.scriptId)
        XCTAssertTrue(savedWords.isEmpty)
    }

    func test_extractAndSaveWords_whenScriptDeletedDuringExtraction_thenDoesNotRecreateIt() async throws {
        let context = try await makeContext(words: [WordData(lemma: "late", pos: "형", meaning: "늦음")])
        context.extractor.suspend = true
        let started = expectation(description: "AI 요청 시작")
        context.extractor.started = started
        let extraction = Task { try await context.service.extractAndSaveWords(for: context.scriptId) }
        defer { extraction.cancel(); context.extractor.resume() }
        await fulfillment(of: [started], timeout: 2)
        guard context.extractor.isSuspended else { return }
        try await context.repository.deleteScript(id: context.scriptId)
        context.extractor.resume()
        do {
            try await extraction.value
            XCTFail("Expected missing script")
        } catch is ScriptRepositoryError {}
        let savedWords = try await context.service.fetchWords(for: context.scriptId)
        XCTAssertTrue(savedWords.isEmpty)
    }

    private func makeContext(
        words: [WordData] = [],
        error: Error? = nil
    ) async throws -> WordExtractionTestContext {
        let dbQueue = try DatabaseQueue()
        try AppDatabaseMigrator.migrate(dbQueue)
        let repository = ScriptRepository(dbQueue: dbQueue)
        let scriptService = ScriptManagementService(scriptRepository: repository)
        let script = try await scriptService.createScript(scriptData: Self.scriptData())
        let extractor = FakeWordExtractor(words: words, error: error)
        let service = WordExtractionService(
            dbQueue: dbQueue,
            scriptRepository: repository,
            scriptManagementService: scriptService,
            wordExtractor: extractor
        )

        return WordExtractionTestContext(
            dbQueue: dbQueue,
            repository: repository,
            service: service,
            extractor: extractor,
            scriptId: try XCTUnwrap(script.id)
        )
    }

    private func insertWord(_ word: Word, context: WordExtractionTestContext) async throws {
        try await context.dbQueue.write { db in
            var word = word
            _ = try context.repository.save(word: &word, in: db)
        }
    }

    private static func scriptData() -> ScriptData {
        ScriptData(
            title: "Word extraction script",
            sentences: [
                SentenceData(
                    orderIndex: 0,
                    englishText: "I encountered an enormous challenge.",
                    koreanText: "나는 거대한 도전에 마주쳤다.",
                    chunks: [
                        ChunkData(
                            orderIndex: 0,
                            englishText: "I encountered an enormous challenge.",
                            koreanText: "나는 거대한 도전에 마주쳤다."
                        )
                    ]
                )
            ]
        )
    }
}

private struct WordExtractionTestContext {
    let dbQueue: DatabaseQueue
    let repository: ScriptRepository
    let service: WordExtractionService
    let extractor: FakeWordExtractor
    let scriptId: Int64
}

@MainActor
private final class FakeWordExtractor: WordExtracting {
    private let words: [WordData]
    private let error: Error?
    private(set) var callCount = 0
    private(set) var inputs: [String] = []
    var onExtract: (() -> Void)?
    var suspend = false
    private var pending: CheckedContinuation<Void, Never>?
    var started: XCTestExpectation?
    var isSuspended: Bool { pending != nil }

    init(words: [WordData], error: Error?) {
        self.words = words
        self.error = error
    }

    func extractWords(from content: String) async throws -> [WordData] {
        callCount += 1
        inputs.append(content)
        if suspend {
            await withCheckedContinuation { continuation in
                pending = continuation
                started?.fulfill()
                started = nil
            }
        }
        onExtract?()

        if let error {
            throw error
        }

        return words
    }

    func resume() {
        pending?.resume()
        pending = nil
    }
}
