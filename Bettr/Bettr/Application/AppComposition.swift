import BettrAI
import SwiftUI

/// 앱 시작점의 조립 경계입니다. 기능에는 계약 또는 해당 화면의 생성 함수만 전달합니다.
@MainActor
final class AppComposition {
    private let scriptService: any ScriptManagementServiceProtocol
    private let wordService: any WordExtractionServicing
    private let analyzer: any ScriptAnalyzing
    private let audioService: any AudioPlaybackServiceProtocol
    private let rateLimiter: any AnalysisRateLimiting
    private let textRecognizer: any TextRecognizing
    private let pdfExtractor: any PDFTextExtracting

    // iOS 26.2의 MainActor deinit 런타임 오류를 우회한다. (swiftlang/swift@29245e4)
    nonisolated deinit {}

    init(
        scriptService: any ScriptManagementServiceProtocol,
        wordService: any WordExtractionServicing,
        analyzer: any ScriptAnalyzing,
        audioService: any AudioPlaybackServiceProtocol,
        rateLimiter: any AnalysisRateLimiting,
        textRecognizer: any TextRecognizing,
        pdfExtractor: any PDFTextExtracting
    ) {
        self.scriptService = scriptService
        self.wordService = wordService
        self.analyzer = analyzer
        self.audioService = audioService
        self.rateLimiter = rateLimiter
        self.textRecognizer = textRecognizer
        self.pdfExtractor = pdfExtractor
    }

    static func live(database: AppDatabase) -> AppComposition {
        let repository = ScriptRepository(dbQueue: database.dbQueue)
        let scriptService = ScriptManagementService(scriptRepository: repository)
        let adapter = FirebaseGeminiAdapter()
        return AppComposition(
            scriptService: scriptService,
            wordService: WordExtractionService(
                dbQueue: database.dbQueue,
                scriptRepository: repository,
                scriptManagementService: scriptService,
                wordExtractor: adapter
            ),
            analyzer: adapter,
            audioService: AudioPlaybackService(),
            rateLimiter: LocalRateLimiter.shared,
            textRecognizer: TextRecognitionService(),
            pdfExtractor: PDFTextExtractor()
        )
    }

    func stop() {
        audioService.stop()
    }

    func makeHomeListModel() -> HomeListModel {
        HomeListModel(scriptService: scriptService)
    }

    func makeHomeImportModel() -> HomeImportModel {
        HomeImportModel(textRecognizer: textRecognizer, pdfExtractor: pdfExtractor)
    }

    func makeHomeView(model: HomeListModel, importModel: HomeImportModel) -> HomeView {
        HomeView(model: model, importModel: importModel)
    }

    func makeScriptConfirmView(initialText: String?, initialTitle: String?) -> ScriptConfirmView {
        ScriptConfirmView(
            initialText: initialText,
            initialTitle: initialTitle,
            viewModel: makeScriptConfirmViewModel()
        )
    }

    func makeScriptConfirmViewModel(
        clock: any ScriptConfirmClock = ContinuousScriptConfirmClock()
    ) -> ScriptConfirmViewModel {
        ScriptConfirmViewModel(
            analyzer: analyzer,
            scriptService: scriptService,
            rateLimiter: rateLimiter,
            clock: clock
        )
    }

    func makeMemorizationView(scriptId: Int64, scriptTitle: String) -> MemorizationView {
        MemorizationView(
            viewModel: MemorizationViewModel(
                scriptId: scriptId,
                scriptTitle: scriptTitle,
                scriptService: scriptService,
                audioService: audioService
            ),
            wordListViewModel: WordListViewModel(scriptId: scriptId, wordExtractionService: wordService),
            makeFeedbackHistory: { self.makeFeedbackHistoryView(scriptId: scriptId) }
        )
    }

    func makeFeedbackHistoryView(scriptId: Int64) -> FeedbackHistoryView {
        FeedbackHistoryView(
            viewModel: FeedbackHistoryViewModel(scriptId: scriptId, scriptService: scriptService),
            makeRecording: { scriptId, title, sentences in
                self.makeRecordingView(scriptId: scriptId, scriptTitle: title, sentences: sentences)
            },
            makeFeedbackResult: { summaryId, _ in
                self.makeFeedbackResultView(scriptId: scriptId, summaryId: summaryId)
            }
        )
    }

    func makeRecordingView(scriptId: Int64, scriptTitle: String, sentences: [String]) -> RecordingView {
        RecordingView(
            scriptTitle: scriptTitle,
            viewModel: makeRecordingViewModel(scriptId: scriptId, sentences: sentences)
        )
    }

    func makeRecordingViewModel(
        scriptId: Int64,
        sentences: [String],
        clock: any RecordingClock = ContinuousRecordingClock()
    ) -> RecordingViewModel {
        RecordingViewModel(
            scriptId: scriptId,
            sentences: sentences,
            scriptManagementService: scriptService,
            permissions: SystemRecordingPermissions(),
            capture: SpeechRecordingCapture(),
            clock: clock
        )
    }

    func makeFeedbackResultView(scriptId: Int64, summaryId: Int64) -> FeedbackResultView {
        FeedbackResultView(viewModel: FeedbackResultViewModel(
            scriptId: scriptId,
            summaryId: summaryId,
            scriptManagementService: scriptService
        ))
    }
}
