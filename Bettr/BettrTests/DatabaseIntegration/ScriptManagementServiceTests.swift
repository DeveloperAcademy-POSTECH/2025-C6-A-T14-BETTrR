import BettrAI
import XCTest
import GRDB
@testable import Bettr

final class ScriptManagementServiceTests: XCTestCase {
    var sut: ScriptManagementService!
    var scriptRepository: ScriptRepository!
    var dbQueue: DatabaseQueue!
    
    override func setUp() async throws {
        try await super.setUp()
        
        dbQueue = try DatabaseQueue()
        try await AppDatabaseMigrator.migrate(dbQueue)
        scriptRepository = await ScriptRepository(dbQueue: dbQueue)
        sut = await ScriptManagementService(scriptRepository: scriptRepository)
    }
    
    override func tearDown() {
        sut = nil
        scriptRepository = nil
        dbQueue = nil
        super.tearDown()
    }

    // MARK: - Script Create Tests
    
    func test_createScript_whenValidScriptDataProvided_thenScriptIsCreatedSuccessfully() async throws {
        // Given: 유효한 ScriptData가 존재할 때
        let scriptData = ScriptData(
            title: "Test Script",
            sentences: [
                SentenceData(
                    orderIndex: 0,
                    englishText: "Hello world",
                    koreanText: "안녕 세상",
                    chunks: [
                        ChunkData(orderIndex: 0, englishText: "Hello", koreanText: "안녕"),
                        ChunkData(orderIndex: 1, englishText: "world", koreanText: "세상")
                    ]
                )
            ]
        )
        
        // When: createScript를 호출했을 때
        let createdScript = try await sut.createScript(scriptData: scriptData)
        
        // Then: Script가 성공적으로 생성되어야 함
        XCTAssertNotNil(createdScript.id)
        XCTAssertEqual(createdScript.title, "Test Script")
        XCTAssertNotNil(createdScript.createdAt)
        XCTAssertNotNil(createdScript.lastViewedAt)
    }
    
    func test_createScript_whenScriptCreated_thenScriptExistsInDatabase() async throws {
        // Given: ScriptData가 존재할 때
        let scriptData = ScriptData(
            title: "Database Test Script",
            sentences: [
                SentenceData(
                    orderIndex: 0,
                    englishText: "A single sentence.",
                    koreanText: "하나의 문장.",
                    chunks: [ChunkData(orderIndex: 0, englishText: "Dummy", koreanText: "더미")]
                )
            ]
        )
        
        // When: Script를 생성했을 때
        let createdScript = try await sut.createScript(scriptData: scriptData)
        
        // Then: 데이터베이스에 Script가 존재해야 함
        let fetchedScript = try await dbQueue.read { db in
            try Script.fetchOne(db, key: createdScript.id)
        }
        
        XCTAssertNotNil(fetchedScript)
        XCTAssertEqual(fetchedScript?.title, "Database Test Script")
    }
    
    func test_createScript_whenSentencesProvided_thenSentencesAreCreatedWithCorrectOrder() async throws {
        // Given: 여러 문장을 포함한 ScriptData가 존재할 때
        let scriptData = ScriptData(
            title: "Multi Sentence Script",
            sentences: [
                SentenceData(
                    orderIndex: 10,
                    englishText: "First sentence",
                    koreanText: "첫 번째 문장",
                    chunks: [ChunkData(orderIndex: 0, englishText: "Dummy1", koreanText: "더미1")]
                ),
                SentenceData(
                    orderIndex: 20,
                    englishText: "Second sentence",
                    koreanText: "두 번째 문장",
                    chunks: [ChunkData(orderIndex: 0, englishText: "Dummy2", koreanText: "더미2")]
                )
            ]
        )
        
        // When: Script를 생성했을 때
        let createdScript = try await sut.createScript(scriptData: scriptData)
        
        // Then: Sentence들이 올바른 순서로 생성되어야 함
        let sentences = try await dbQueue.read { db in
            try Sentence
                .filter(Column("scriptId") == createdScript.id!)
                .order(Column("orderIndex"))
                .fetchAll(db)
        }
        
        XCTAssertEqual(sentences.count, 2)
        XCTAssertEqual(sentences[0].orderIndex, 10)
        XCTAssertEqual(sentences[0].englishText, "First sentence")
        XCTAssertEqual(sentences[1].orderIndex, 20)
        XCTAssertEqual(sentences[1].englishText, "Second sentence")
    }
    
    func test_createScript_whenChunksProvided_thenChunksAreCreatedWithCorrectOrder() async throws {
        // Given: Chunk를 포함한 Sentence가 존재할 때
        let scriptData = ScriptData(
            title: "Chunked Script",
            sentences: [
                SentenceData(
                    orderIndex: 10,
                    englishText: "Hello world today",
                    koreanText: "안녕 세상 오늘",
                    chunks: [
                        ChunkData(orderIndex: 10, englishText: "Hello", koreanText: "안녕"),
                        ChunkData(orderIndex: 20, englishText: "world", koreanText: "세상"),
                        ChunkData(orderIndex: 30, englishText: "today", koreanText: "오늘")
                    ]
                )
            ]
        )
        
        // When: Script를 생성했을 때
        let createdScript = try await sut.createScript(scriptData: scriptData)
        
        // Then: Chunk들이 올바른 순서로 생성되어야 함
        let sentence = try await dbQueue.read { db in
            try Sentence
                .filter(Column("scriptId") == createdScript.id!)
                .fetchOne(db)
        }
        
        let chunks = try await dbQueue.read { db in
            try Chunk
                .filter(Column("sentenceId") == sentence!.id!)
                .order(Column("orderIndex"))
                .fetchAll(db)
        }
        
        XCTAssertEqual(chunks.count, 3)
        XCTAssertEqual(chunks[0].orderIndex, 10)
        XCTAssertEqual(chunks[0].englishText, "Hello")
        XCTAssertEqual(chunks[1].orderIndex, 20)
        XCTAssertEqual(chunks[1].englishText, "world")
        XCTAssertEqual(chunks[2].orderIndex, 30)
        XCTAssertEqual(chunks[2].englishText, "today")
    }

    func test_createScript_whenChunkInsertFails_thenRollsBackAllRelatedRecords() async throws {
        try await dbQueue.write { db in
            try db.execute(sql: """
                CREATE TRIGGER fail_second_chunk
                BEFORE INSERT ON chunk
                WHEN NEW.orderIndex = 1
                BEGIN
                    SELECT RAISE(ABORT, 'forced chunk insert failure');
                END
                """)
        }

        let scriptData = ScriptData(
            title: "Rollback script",
            sentences: [
                SentenceData(
                    orderIndex: 0,
                    englishText: "A sentence.",
                    koreanText: "문장입니다.",
                    chunks: [
                        ChunkData(orderIndex: 0, englishText: "A", koreanText: "가"),
                        ChunkData(orderIndex: 1, englishText: "sentence", koreanText: "문장")
                    ]
                )
            ]
        )

        do {
            _ = try await sut.createScript(scriptData: scriptData)
            XCTFail("Expected chunk insert failure")
        } catch {
            // The trigger failure is the expected transaction rollback path.
        }

        try await dbQueue.read { db in
            XCTAssertEqual(try Script.fetchCount(db), 0)
            XCTAssertEqual(try Sentence.fetchCount(db), 0)
            XCTAssertEqual(try Chunk.fetchCount(db), 0)
        }
    }

    @MainActor
    func test_extractAndSaveWords_whenWordDataProvided_thenPersistsSequentialOrderIndexes() async throws {
        let script = try await sut.createScript(
            scriptData: ScriptData(
                title: "Word test script",
                sentences: [
                    SentenceData(
                        orderIndex: 0,
                        englishText: "A sentence.",
                        koreanText: "문장입니다.",
                        chunks: [
                            ChunkData(
                                orderIndex: 0,
                                englishText: "A sentence.",
                                koreanText: "문장입니다."
                            )
                        ]
                    )
                ]
            )
        )
        let wordExtractionService = WordExtractionService(
            dbQueue: dbQueue,
            scriptRepository: scriptRepository,
            wordExtractor: ScriptManagementFakeWordExtractor(
                words: [
                    WordData(lemma: "encounter", pos: "동", meaning: "마주치다"),
                    WordData(lemma: "challenge", pos: "명", meaning: "도전")
                ]
            )
        )

        let scriptId = try XCTUnwrap(script.id)
        try await wordExtractionService.extractAndSaveWords(for: scriptId)
        let savedWords = try await wordExtractionService.fetchWords(for: scriptId)

        XCTAssertEqual(savedWords.map(\.orderIndex), [0, 1])
        XCTAssertEqual(savedWords.map(\.lemma), ["encounter", "challenge"])
    }
    
    func test_createScript_whenComplexDataProvided_thenAllRelationshipsAreCreatedCorrectly() async throws {
        // Given: 복잡한 ScriptData가 존재할 때
        let scriptData = ScriptData(
            title: "Complex Script",
            sentences: [
                SentenceData(
                    orderIndex: 0,
                    englishText: "First sentence",
                    koreanText: "첫 번째 문장",
                    chunks: [
                        ChunkData(orderIndex: 0, englishText: "First", koreanText: "첫 번째"),
                        ChunkData(orderIndex: 1, englishText: "sentence", koreanText: "문장")
                    ]
                ),
                SentenceData(
                    orderIndex: 1,
                    englishText: "Second sentence",
                    koreanText: "두 번째 문장",
                    chunks: [
                        ChunkData(orderIndex: 0, englishText: "Second", koreanText: "두 번째"),
                        ChunkData(orderIndex: 1, englishText: "sentence", koreanText: "문장")
                    ]
                )
            ]
        )
        
        // When: Script를 생성했을 때
        let createdScript = try await sut.createScript(scriptData: scriptData)
        
        // Then: 모든 관계가 올바르게 생성되어야 함
        let scriptCount = try await dbQueue.read { db in
            try Script.fetchCount(db)
        }
        let sentenceCount = try await dbQueue.read { db in
            try Sentence.filter(Column("scriptId") == createdScript.id!).fetchCount(db)
        }
        let chunkCount = try await dbQueue.read { db in
            try Chunk.fetchCount(db)
        }
        
        XCTAssertEqual(scriptCount, 1)
        XCTAssertEqual(sentenceCount, 2)
        XCTAssertEqual(chunkCount, 4)
    }
    
    func test_createScript_whenEmptySentences_thenThrowsError() async throws {
        // Given: 문장이 없는 ScriptData가 존재할 때
        let scriptData = ScriptData(
            title: "Empty Script",
            sentences: []
        )
        
        // When-Then: Script 생성 시 오류가 발생해야 함
        do {
            _ = try await sut.createScript(scriptData: scriptData)
            XCTFail("Expected validationError, but no error was thrown.")
        } catch {
            XCTAssertEqual(
                (error as? ScriptRepositoryError)?.errorDescription,
                ScriptRepositoryError.validationError(message: "A Script must contain at least one sentence.").errorDescription
            )
        }
    }
    
    func test_createScript_whenEmptyChunks_thenThrowsError() async throws {
        // Given: Chunk가 없는 Sentence가 포함된 ScriptData가 존재할 때
        let scriptData = ScriptData(
            title: "Script with Empty Chunks",
            sentences: [
                SentenceData(
                    orderIndex: 0,
                    englishText: "Sentence with no chunks.",
                    koreanText: "청크 없는 문장.",
                    chunks: []
                )
            ]
        )
        
        // When-Then: Script 생성 시 검증 오류가 발생해야 함
        do {
            _ = try await sut.createScript(scriptData: scriptData)
            XCTFail("Expected validationError, but no error was thrown.")
        } catch {
            XCTAssertEqual(
                (error as? ScriptRepositoryError)?.errorDescription,
                ScriptRepositoryError.validationError(message: "A Sentence must contain at least one chunk.").errorDescription
            )
        }
    }
    
    // MARK: - Script Read Tests
    
    func test_fetchScript_whenScriptExists_thenReturnsScript() async throws {
        // Given: Script가 존재할 때
        let scriptData = ScriptData(
            title: "Fetchable Script",
            sentences: [
                SentenceData(
                    orderIndex: 0,
                    englishText: "A sentence.",
                    koreanText: "문장.",
                    chunks: [ChunkData(orderIndex: 0, englishText: "Dummy", koreanText: "더미")]
                )
            ]
        )
        let createdScript = try await sut.createScript(scriptData: scriptData)
        
        // When: 해당 Script ID로 조회했을 때
        let fetchedScript = try await sut.fetchScript(id: createdScript.id!)
        
        // Then: 올바른 Script가 반환되어야 함
        XCTAssertNotNil(fetchedScript)
        XCTAssertEqual(fetchedScript?.title, "Fetchable Script")
        XCTAssertEqual(fetchedScript?.id, createdScript.id)
    }
    
    func test_fetchScript_whenScriptDoesNotExist_thenReturnsNil() async throws {
        // Given: 존재하지 않는 Script ID가 있을 때
        let nonExistentId: Int64 = 9999
        
        // When: 해당 ID로 Script를 조회했을 때
        let fetchedScript = try await sut.fetchScript(id: nonExistentId)
        
        // Then: nil이 반환되어야 함
        XCTAssertNil(fetchedScript)
    }
    
    func test_fetchAllScripts_whenScriptsExist_thenReturnsAllScripts() async throws {
        // Given: 여러 Script가 존재할 때
        let scriptData1 = ScriptData(
            title: "Script One",
            sentences: [
                SentenceData(
                    orderIndex: 0,
                    englishText: "S1.",
                    koreanText: "S1.",
                    chunks: [ChunkData(orderIndex: 0, englishText: "Dummy1", koreanText: "더미1")]
                )
            ]
        )
        let scriptData2 = ScriptData(
            title: "Script Two",
            sentences: [
                SentenceData(
                    orderIndex: 0,
                    englishText: "S2.",
                    koreanText: "S2.",
                    chunks: [ChunkData(orderIndex: 0, englishText: "Dummy2", koreanText: "더미2")]
                )
            ]
        )
        _ = try await sut.createScript(scriptData: scriptData1)
        _ = try await sut.createScript(scriptData: scriptData2)
        
        // When: 모든 Script를 조회했을 때
        let allScripts = try await sut.fetchAllScripts()
        
        // Then: 모든 Script가 반환되어야 함
        XCTAssertEqual(allScripts.count, 2)
        XCTAssertTrue(allScripts.contains(where: { $0.title == "Script One" }))
        XCTAssertTrue(allScripts.contains(where: { $0.title == "Script Two" }))
    }
    
    func test_fetchAllScripts_whenNoScriptsExist_thenReturnsEmptyArray() async throws {
        // Given: 데이터베이스에 Script가 없을 때
        
        // When: 모든 Script를 조회했을 때
        let allScripts = try await sut.fetchAllScripts()
        
        // Then: 빈 배열이 반환되어야 함
        XCTAssertTrue(allScripts.isEmpty)
    }

    // MARK: - Script Read with Relations Tests

    @MainActor
    func test_feedbackSnapshot_filtersDetailsByScriptAndSelectedSummary() async throws {
        let data = ScriptData(title: "Snapshot", sentences: [
            SentenceData(orderIndex: 0, englishText: "Hello", koreanText: "안녕", chunks: [
                ChunkData(orderIndex: 0, englishText: "Hello", koreanText: "안녕")
            ])
        ])
        let first = try await sut.createScript(scriptData: data)
        let second = try await sut.createScript(scriptData: data)
        let firstID = try XCTUnwrap(first.id)
        let secondID = try XCTUnwrap(second.id)

        func saveSummary(_ scriptID: Int64, word: String) async throws -> FeedbackSummary {
            try await sut.createFeedbackSummary(
                scriptId: scriptID, sessionID: UUID().uuidString.lowercased(), createdAt: Date(),
                sentences: ["Hello"], accuracy: 0, missingWordCount: 1, addedWordCount: 0,
                replacedWordCount: 0, practiceDuration: 1,
                feedbackDetailsData: [(.missing(expected: word), word, 0, 0)]
            )
        }
        let one = try await saveSummary(firstID, word: "one")
        _ = try await saveSummary(firstID, word: "two")
        let other = try await saveSummary(secondID, word: "other")

        let history = try await sut.fetchFeedbackSnapshot(scriptId: firstID, summaryId: nil)
        XCTAssertEqual(history.script.id, firstID)
        XCTAssertEqual(history.sentences.map(\.englishText), ["Hello"])
        XCTAssertEqual(history.summaries.count, 2)
        XCTAssertEqual(Set(history.details.compactMap(\.wordDiffExpected)), Set(["one", "two"]))

        let result = try await sut.fetchFeedbackSnapshot(scriptId: firstID, summaryId: try XCTUnwrap(one.id))
        XCTAssertEqual(result.summaries.count, 2)
        XCTAssertEqual(result.details.compactMap(\.wordDiffExpected), ["one"])

        let foreignResult = try await sut.fetchFeedbackSnapshot(scriptId: firstID, summaryId: try XCTUnwrap(other.id))
        XCTAssertTrue(foreignResult.details.isEmpty)
        XCTAssertFalse(foreignResult.summaries.contains { $0.id == other.id })

        try await sut.deleteScript(id: firstID)
        do {
            _ = try await sut.fetchFeedbackSnapshot(scriptId: firstID, summaryId: nil)
            XCTFail("Expected deleted script to be missing")
        } catch {
            XCTAssertTrue((error as? ScriptRepositoryError)?.isNotFoundError == true)
        }
    }

    func test_fetchScriptWithSentences_whenScriptExistsWithSentences_thenReturnsScriptAndSentences() async throws {
        // Given: 여러 문장을 포함한 Script가 존재할 때
        let scriptData = ScriptData(
            title: "Script with Sentences",
            sentences: [
                SentenceData(
                    orderIndex: 0,
                    englishText: "First sentence.",
                    koreanText: "첫 번째 문장.",
                    chunks: [ChunkData(orderIndex: 0, englishText: "First", koreanText: "첫 번째")]
                ),
                SentenceData(
                    orderIndex: 1,
                    englishText: "Second sentence.",
                    koreanText: "두 번째 문장.",
                    chunks: [ChunkData(orderIndex: 0, englishText: "Second", koreanText: "두 번째")]
                )
            ]
        )
        let createdScript = try await sut.createScript(scriptData: scriptData)

        // When: Script와 연관된 Sentence들을 함께 조회했을 때
        let result = try await sut.fetchScriptWithSentences(id: createdScript.id!)

        // Then: Script와 Sentence들이 올바르게 반환되어야 함
        XCTAssertEqual(result.script.id, createdScript.id)
        XCTAssertEqual(result.script.title, "Script with Sentences")
        XCTAssertEqual(result.sentences.count, 2)
        XCTAssertEqual(result.sentences[0].englishText, "First sentence.")
        XCTAssertEqual(result.sentences[1].englishText, "Second sentence.")
    }

    func test_fetchScriptWithSentences_whenScriptDoesNotExist_thenThrowsError() async throws {
        // Given: 존재하지 않는 Script ID가 있을 때
        let nonExistentId: Int64 = 9999

        // When-Then: 해당 ID로 Script와 Sentence들을 조회했을 때 notFound 오류가 발생해야 함
        do {
            _ = try await sut.fetchScriptWithSentences(id: nonExistentId)
            XCTFail("Expected notFound error, but no error was thrown.")
        } catch {
            XCTAssertEqual(
                (error as? ScriptRepositoryError)?.errorDescription,
                ScriptRepositoryError.notFound(message: "Script with ID \(nonExistentId) not found.").errorDescription
            )
        }
    }

    func test_fetchScriptWithSentencesAndChunks_whenScriptExistsWithSentencesAndChunks_thenReturnsScriptSentencesAndChunks() async throws {
        // Given: 여러 문장과 청크를 포함한 Script가 존재할 때
        let scriptData = ScriptData(
            title: "Script with Sentences and Chunks",
            sentences: [
                SentenceData(
                    orderIndex: 0,
                    englishText: "Hello world.",
                    koreanText: "안녕 세상.",
                    chunks: [
                        ChunkData(orderIndex: 0, englishText: "Hello", koreanText: "안녕"),
                        ChunkData(orderIndex: 1, englishText: "world", koreanText: "세상")
                    ]
                ),
                SentenceData(
                    orderIndex: 1,
                    englishText: "How are you?",
                    koreanText: "잘 지내?",
                    chunks: [
                        ChunkData(orderIndex: 0, englishText: "How", koreanText: "어떻게"),
                        ChunkData(orderIndex: 1, englishText: "are", koreanText: "지내"),
                        ChunkData(orderIndex: 2, englishText: "you", koreanText: "너")
                    ]
                )
            ]
        )
        let createdScript = try await sut.createScript(scriptData: scriptData)

        // When: Script, Sentence, Chunk들을 함께 조회했을 때
        let result = try await sut.fetchScriptWithSentencesAndChunks(id: createdScript.id!)

        // Then: Script, Sentence, Chunk들이 올바르게 반환되어야 함
        XCTAssertEqual(result.script.id, createdScript.id)
        XCTAssertEqual(result.script.title, "Script with Sentences and Chunks")
        XCTAssertEqual(result.sentences.count, 2)

        // 첫 번째 문장 검증
        XCTAssertEqual(result.sentences[0].sentence.englishText, "Hello world.")
        XCTAssertEqual(result.sentences[0].chunks.count, 2)
        XCTAssertEqual(result.sentences[0].chunks[0].englishText, "Hello")
        XCTAssertEqual(result.sentences[0].chunks[1].englishText, "world")

        // 두 번째 문장 검증
        XCTAssertEqual(result.sentences[1].sentence.englishText, "How are you?")
        XCTAssertEqual(result.sentences[1].chunks.count, 3)
        XCTAssertEqual(result.sentences[1].chunks[0].englishText, "How")
        XCTAssertEqual(result.sentences[1].chunks[1].englishText, "are")
        XCTAssertEqual(result.sentences[1].chunks[2].englishText, "you")
    }

    func test_fetchScriptWithSentencesAndChunks_whenScriptDoesNotExist_thenThrowsError() async throws {
        // Given: 존재하지 않는 Script ID가 있을 때
        let nonExistentId: Int64 = 9999

        // When-Then: 해당 ID로 Script, Sentence, Chunk들을 조회했을 때 notFound 오류가 발생해야 함
        do {
            _ = try await sut.fetchScriptWithSentencesAndChunks(id: nonExistentId)
            XCTFail("Expected notFound error, but no error was thrown.")
        } catch {
            XCTAssertEqual(
                (error as? ScriptRepositoryError)?.errorDescription,
                ScriptRepositoryError.notFound(message: "Script with ID \(nonExistentId) not found.").errorDescription
            )
        }
    }

    // MARK: - Script Update Tests

    func test_updateLastViewedAt_whenTitleAlreadyChanged_thenUpdatesOnlyTimestamp() async throws {
        let script = try await insertScriptForMetadataUpdate()
        let scriptID = try XCTUnwrap(script.id)
        try await sut.updateScriptTitle(scriptId: scriptID, newTitle: "Latest Title")
        try await dbQueue.write { db in
            try db.execute(sql: """
                CREATE TRIGGER reject_unrelated_metadata_update
                BEFORE UPDATE OF title, createdAt ON script
                BEGIN
                    SELECT RAISE(ABORT, 'viewing must change only lastViewedAt');
                END
                """)
        }

        try await sut.updateLastViewedAt(forScriptId: scriptID)

        let fetched = try await sut.fetchScript(id: scriptID)
        let updated = try XCTUnwrap(fetched)
        XCTAssertGreaterThan(updated.lastViewedAt, script.lastViewedAt)
        XCTAssertEqual(updated.title, "Latest Title")
        XCTAssertEqual(updated.createdAt, script.createdAt)
    }

    func test_updateLastViewedAt_afterDeletion_thenThrowsWithoutReinserting() async throws {
        let script = try await insertScriptForMetadataUpdate()
        let scriptID = try XCTUnwrap(script.id)
        try await sut.deleteScript(id: scriptID)

        do {
            try await sut.updateLastViewedAt(forScriptId: scriptID)
            XCTFail("Expected notFound error, but no error was thrown.")
        } catch {
            XCTAssertTrue((error as? ScriptRepositoryError)?.isNotFoundError == true)
        }
        let fetched = try await sut.fetchScript(id: scriptID)
        XCTAssertNil(fetched)
    }
    
    func test_updateScriptTitle_whenScriptExists_thenUpdatesOnlyTitle() async throws {
        let script = try await insertScriptForMetadataUpdate()
        let scriptID = try XCTUnwrap(script.id)
        try await dbQueue.write { db in
            try db.execute(sql: """
                CREATE TRIGGER reject_unrelated_metadata_update
                BEFORE UPDATE OF lastViewedAt, createdAt ON script
                BEGIN
                    SELECT RAISE(ABORT, 'renaming must change only title');
                END
                """)
        }

        try await sut.updateScriptTitle(scriptId: scriptID, newTitle: "Updated Title")

        let fetched = try await sut.fetchScript(id: scriptID)
        let updated = try XCTUnwrap(fetched)
        XCTAssertEqual(updated.title, "Updated Title")
        XCTAssertEqual(updated.lastViewedAt, script.lastViewedAt)
        XCTAssertEqual(updated.createdAt, script.createdAt)
    }
    
    func test_updateScriptTitle_whenScriptDoesNotExist_thenThrowsError() async throws {
        // Given: 존재하지 않는 Script ID가 있을 때
        let nonExistentId: Int64 = 9999
        let newTitle = "Any Title"
        
        // When-Then: 업데이트 시 notFound 오류가 발생해야 함
        do {
            try await sut.updateScriptTitle(scriptId: nonExistentId, newTitle: newTitle)
            XCTFail("Expected notFound error, but no error was thrown.")
        } catch {
            XCTAssertEqual(
                (error as? ScriptRepositoryError)?.errorDescription,
                ScriptRepositoryError.notFound(message: "Script with ID \(nonExistentId) not found.").errorDescription
            )
        }
    }

    // MARK: - Script Delete Tests

    func test_deleteScript_whenScriptExists_thenDeletesScriptAndAllRelatedEntities() async throws {
        // Given: Script와 연관된 모든 엔티티들이 존재할 때
        let scriptData = ScriptData(
            title: "Script to be deleted",
            sentences: [
                SentenceData(
                    orderIndex: 0,
                    englishText: "Sentence 1",
                    koreanText: "문장 1",
                    chunks: [
                        ChunkData(orderIndex: 0, englishText: "Chunk 1", koreanText: "청크 1")
                    ]
                )
            ]
        )
        let createdScript = try await sut.createScript(scriptData: scriptData)
        let scriptId = createdScript.id!
        _ = try await sut.createFeedbackSummary(
            scriptId: scriptId,
            sessionID: UUID().uuidString.lowercased(), createdAt: Date(), sentences: ["Sentence 1"],
            accuracy: 1,
            missingWordCount: 0,
            addedWordCount: 0,
            replacedWordCount: 0,
            practiceDuration: 10,
            feedbackDetailsData: [
                (
                    wordDiff: .matched(word: "Sentence"),
                    originalText: "Sentence",
                    sentenceIndex: 0,
                    wordIndex: 0
                )
            ]
        )
        try await dbQueue.write { db in
            var word = Word(
                scriptId: scriptId,
                lemma: "sentence",
                pos: "명",
                meaning: "문장",
                orderIndex: 0
            )
            try word.insert(db)
        }

        // When: Script를 삭제했을 때
        try await sut.deleteScript(id: scriptId)

        // Then: Script와 모든 연관 엔티티들이 삭제되어야 함
        let fetchedScript = try await sut.fetchScript(id: scriptId)
        XCTAssertNil(fetchedScript)

        let sentenceCount = try await dbQueue.read { db in
            try Sentence.filter(Column("scriptId") == scriptId).fetchCount(db)
        }
        XCTAssertEqual(sentenceCount, 0)

        let chunkCount = try await dbQueue.read { db in
            try Chunk.fetchCount(db)
        }
        XCTAssertEqual(chunkCount, 0)

        try await dbQueue.read { db in
            XCTAssertEqual(try FeedbackSummary.fetchCount(db), 0)
            XCTAssertEqual(try FeedbackDetail.fetchCount(db), 0)
            XCTAssertEqual(try Word.fetchCount(db), 0)
            XCTAssertNoThrow(try db.checkForeignKeys())
        }
    }

    // MARK: - Feedback Create Tests

    @MainActor
    func test_feedbackSessionReapplyPreservesOriginalAndRejectsConflicts() async throws {
        let data = ScriptData(title: "Feedback", sentences: [
            SentenceData(orderIndex: 0, englishText: "Hello", koreanText: "안녕", chunks: [
                ChunkData(orderIndex: 0, englishText: "Hello", koreanText: "안녕")
            ])
        ])
        let script = try await sut.createScript(scriptData: data)
        let scriptID = try XCTUnwrap(script.id)
        let session = UUID().uuidString.lowercased()
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        func save(_ id: String, word: String) async throws -> FeedbackSummary {
            try await sut.createFeedbackSummary(
                scriptId: scriptID, sessionID: id, createdAt: date, sentences: ["Hello"],
                accuracy: 0, missingWordCount: 1, addedWordCount: 0, replacedWordCount: 0,
                practiceDuration: 1, feedbackDetailsData: [(.missing(expected: word), word, 0, 0)]
            )
        }
        let first = try await save(session, word: "Hello")
        let repeated = try await save(session, word: "Hello")
        XCTAssertEqual(first.id, repeated.id)
        let normalized = try await save(session.uppercased(), word: "Hello")
        XCTAssertEqual(first.id, normalized.id)
        do {
            _ = try await save(session, word: "changed")
            XCTFail("Expected conflicting session to be rejected")
        } catch {
            XCTAssertNotNil(error as? ScriptRepositoryError)
        }
        _ = try await save(UUID().uuidString.lowercased(), word: "Hello")
        let snapshot = try await sut.fetchFeedbackSnapshot(scriptId: scriptID, summaryId: nil)
        XCTAssertEqual(snapshot.summaries.count, 2)
        XCTAssertEqual(snapshot.details.count, 2)
        XCTAssertEqual(snapshot.details.compactMap(\.wordDiffExpected), ["Hello", "Hello"])
    }

    @MainActor
    func test_feedbackSessionInvalidIDIsRejectedWithoutWriting() async throws {
        let data = ScriptData(title: "Feedback", sentences: [
            SentenceData(orderIndex: 0, englishText: "Hello", koreanText: "안녕", chunks: [
                ChunkData(orderIndex: 0, englishText: "Hello", koreanText: "안녕")
            ])
        ])
        let script = try await sut.createScript(scriptData: data)
        let scriptID = try XCTUnwrap(script.id)
        do {
            _ = try await sut.createFeedbackSummary(
                scriptId: scriptID, sessionID: "invalid", createdAt: Date(), sentences: ["Hello"],
                accuracy: 1, missingWordCount: 0, addedWordCount: 0, replacedWordCount: 0,
                practiceDuration: 1, feedbackDetailsData: []
            )
            XCTFail("Expected invalid ID to be rejected")
        } catch {
            XCTAssertNotNil(error as? ScriptRepositoryError)
        }
        let snapshot = try await sut.fetchFeedbackSnapshot(scriptId: scriptID, summaryId: nil)
        XCTAssertTrue(snapshot.summaries.isEmpty)
    }
    
    func test_createFeedbackSummary_withWordDiffDetails_thenDetailsAreSavedCorrectly() async throws {
        // Given: 스크립트와 피드백 상세 데이터
        let scriptData = ScriptData(
            title: "Feedback Test Script",
            sentences: [
                SentenceData(
                    orderIndex: 0,
                    englishText: "Hello world.",
                    koreanText: "안녕 세상.",
                    chunks: [
                        ChunkData(orderIndex: 0, englishText: "Hello", koreanText: "안녕"),
                        ChunkData(orderIndex: 1, englishText: "world", koreanText: "세상")
                    ]
                )
            ]
        )
        let createdScript = try await sut.createScript(scriptData: scriptData)
        
        let feedbackDetailsData: [(
            wordDiff: WordDiff,
            originalText: String?,
            sentenceIndex: Int,
            wordIndex: Int
        )] = [
            (
                wordDiff: .missing(expected: "world"),
                originalText: "world",
                sentenceIndex: 0,
                wordIndex: 1
            ),
            (
                wordDiff: .extra(actual: "beautiful"),
                originalText: nil,
                sentenceIndex: 0,
                wordIndex: 2
            ),
            (
                wordDiff: .replaced(expected: "Hello", actual: "Hi"),
                originalText: "Hello",
                sentenceIndex: 0,
                wordIndex: 0
            )
        ]
        
        // When: 피드백 요약을 생성했을 때
        let summary = try await sut.createFeedbackSummary(
            scriptId: createdScript.id!,
            sessionID: UUID().uuidString.lowercased(), createdAt: Date(), sentences: ["Hello world."],
            accuracy: 0.7,
            missingWordCount: 1,
            addedWordCount: 1,
            replacedWordCount: 1,
            practiceDuration: 10.0,
            feedbackDetailsData: feedbackDetailsData
        )
        
        // Then: FeedbackDetail이 올바르게 저장되어야 함
        let fetchedDetails = try await sut.fetchFeedbackDetails(forFeedbackSummaryId: summary.id!)
        
        XCTAssertEqual(fetchedDetails.count, 3)
        
        // Missing Word 검증
        let missingDetail = fetchedDetails.first { $0.wordDiffType == "missing" }
        XCTAssertNotNil(missingDetail)
        XCTAssertEqual(missingDetail?.wordDiff, .missing(expected: "world"))
        XCTAssertEqual(missingDetail?.originalText, "world")
        XCTAssertEqual(missingDetail?.sentenceIndex, 0)
        XCTAssertEqual(missingDetail?.wordIndex, 1)
        
        // Extra Word 검증
        let extraDetail = fetchedDetails.first { $0.wordDiffType == "extra" }
        XCTAssertNotNil(extraDetail)
        XCTAssertEqual(extraDetail?.wordDiff, .extra(actual: "beautiful"))
        XCTAssertNil(extraDetail?.originalText)
        XCTAssertEqual(extraDetail?.sentenceIndex, 0)
        XCTAssertEqual(extraDetail?.wordIndex, 2)
        
        // Replaced Word 검증
        let replacedDetail = fetchedDetails.first { $0.wordDiffType == "replaced" }
        XCTAssertNotNil(replacedDetail)
        XCTAssertEqual(replacedDetail?.wordDiff, .replaced(expected: "Hello", actual: "Hi"))
        XCTAssertEqual(replacedDetail?.originalText, "Hello")
        XCTAssertEqual(replacedDetail?.sentenceIndex, 0)
        XCTAssertEqual(replacedDetail?.wordIndex, 0)
    }

    func test_createFeedbackSummary_whenDetailInsertFails_thenRollsBackSummaryAndDetails() async throws {
        let script = try await sut.createScript(
            scriptData: ScriptData(
                title: "Feedback rollback script",
                sentences: [
                    SentenceData(
                        orderIndex: 0,
                        englishText: "A sentence.",
                        koreanText: "문장입니다.",
                        chunks: [ChunkData(orderIndex: 0, englishText: "A sentence.", koreanText: "문장입니다.")]
                    )
                ]
            )
        )
        let scriptId = try XCTUnwrap(script.id)

        try await dbQueue.write { db in
            try db.execute(sql: """
                CREATE TRIGGER fail_second_feedback_detail
                BEFORE INSERT ON feedback_detail
                WHEN NEW.wordIndex = 1
                BEGIN
                    SELECT RAISE(ABORT, 'forced feedback detail insert failure');
                END
                """)
        }

        do {
            _ = try await sut.createFeedbackSummary(
                scriptId: scriptId,
                sessionID: UUID().uuidString.lowercased(), createdAt: Date(), sentences: ["A sentence."],
                accuracy: 0.8,
                missingWordCount: 1,
                addedWordCount: 1,
                replacedWordCount: 0,
                practiceDuration: 10,
                feedbackDetailsData: [
                    (
                        wordDiff: .missing(expected: "first"),
                        originalText: "first",
                        sentenceIndex: 0,
                        wordIndex: 0
                    ),
                    (
                        wordDiff: .extra(actual: "second"),
                        originalText: nil,
                        sentenceIndex: 0,
                        wordIndex: 1
                    )
                ]
            )
            XCTFail("Expected feedback detail insert failure")
        } catch {
            // The trigger failure is the expected transaction rollback path.
        }

        try await dbQueue.read { db in
            XCTAssertEqual(try FeedbackSummary.filter(Column("scriptId") == scriptId).fetchCount(db), 0)
            XCTAssertEqual(try FeedbackDetail.fetchCount(db), 0)
        }
    }

    func test_database_whenChildReferencesMissingParent_thenRejectsForeignKeyViolation() throws {
        try dbQueue.write { db in
            XCTAssertThrowsError(
                try db.execute(
                    sql: "INSERT INTO sentence (scriptId, orderIndex, englishText, koreanText) VALUES (999, 0, 'Orphan', '고아')"
                )
            )
            XCTAssertThrowsError(
                try db.execute(
                    sql: "INSERT INTO feedback_detail (feedbackSummaryId, wordDiffType, sentenceIndex, wordIndex) VALUES (999, 'missing', 0, 0)"
                )
            )
            XCTAssertNoThrow(try db.checkForeignKeys())
        }
    }

    private func insertScriptForMetadataUpdate() async throws -> Script {
        try await dbQueue.write { db in
            var script = Script(
                title: "Original Title",
                createdAt: Date(timeIntervalSince1970: 100),
                lastViewedAt: Date(timeIntervalSince1970: 200)
            )
            try script.insert(db)
            return script
        }
    }
}

@MainActor
private struct ScriptManagementFakeWordExtractor: WordExtracting {
    let words: [WordData]

    func extractWords(from content: String) async throws -> [WordData] {
        words
    }
}
