
import BettrAI
import Foundation
import AVFoundation

@Observable
final class MemorizationViewModel {
    
    // MARK: - Properties
    
    // MARK: Dependencies (의존성)
    let scriptId: Int64
    let scriptService: ScriptManagementServiceProtocol
    let audioService: AudioPlaybackServiceProtocol
    
    // MARK: Core Data State (핵심 데이터 상태)
    var scriptData: ScriptData?
    var isLoadingScript: Bool = true
    var currentError: AppError? = nil
    private(set) var currentTitle: String
    private(set) var isSavingTitle = false
    private(set) var failedTitleDraft: String?
    var showsTitleSaveError = false
    private var titleSaveRevision = 0
    
    // MARK: Grouped States (그룹화된 상태)
    var uiState = MemorizationUIState()
    var interactionState = MemorizationInteractionState()
    
    // MARK: Playback (서비스 상태에서 파생, 복사본을 두지 않는다)
    var isFullPlaybackActive: Bool {
        return audioService.currentPlaybackMode == .multi
    }
    
    var isSinglePlaybackActive: Bool {
        return audioService.currentPlaybackMode == .single
    }
    
    var isPlaybackPaused: Bool {
        return audioService.isPaused
    }
    
    // MARK: Tasks
    private var toasterTask: Task<Void, Never>?
    
    /// 스크립트 로딩 Task의 소유자는 이 ViewModel입니다. 화면 이탈·재시도·재요청 시 이전 로딩은 취소되고,
    /// `activeLoadID`가 일치하는 마지막 요청의 결과만 상태에 반영됩니다.
    private var loadTask: Task<Void, Never>?
    private var activeLoadID: UUID?
    private var observation: ScriptObservation?
    private var observationID: UUID?
    private(set) var scriptWasDeleted = false

    private enum Visit {
        case unopened, pending, recorded
    }

    private var visit = Visit.unopened
    
    // MARK: - Initialization
    
    init(
        scriptId: Int64,
        scriptTitle: String,
        scriptService: ScriptManagementServiceProtocol,
        audioService: AudioPlaybackServiceProtocol,
    ) {
        self.scriptId = scriptId
        self.currentTitle = scriptTitle
        self.scriptService = scriptService
        self.audioService = audioService
    }
    
    // MARK: - View Lifecycle
    
    @MainActor
    func onAppear() {
        guard !scriptWasDeleted else { return }
        if visit == .unopened { visit = .pending }
        startLoading(observe: true)
    }
    
    @MainActor
    func onDisappear(keepObserving: Bool = false) {
        if !keepObserving { stopObserving() }
        cancelLoading()
        audioService.stop()
    }

    @MainActor
    private func startObserving() {
        guard !scriptWasDeleted else { return }
        stopObserving()
        let id = UUID()
        observationID = id
        observation = scriptService.observeScript(id: scriptId) { [weak self] snapshot in
            guard let self, self.observationID == id, !self.scriptWasDeleted else { return }
            guard let snapshot else {
                self.scriptWasDeleted = true
                self.stopObserving()
                self.cancelLoading()
                self.scriptData = nil
                self.uiState.showFeedbackModal = false
                self.audioService.stop()
                return
            }
            self.cancelLoading()
            self.apply(snapshot, updateTitle: !self.isSavingTitle)
            self.currentError = nil
            if self.visit == .pending {
                self.visit = .recorded
                Task { await self.recordVisit() }
            }
        } onError: { [weak self] error in
            guard let self, self.observationID == id, !self.scriptWasDeleted else { return }
            if self.activeLoadID == nil { self.currentError = error.toAppError() }
        }
    }

    @MainActor
    private func stopObserving() {
        observationID = nil
        observation?.cancel()
        observation = nil
    }

    private func apply(_ snapshot: ScriptContentSnapshot, updateTitle: Bool) {
        let sentences = snapshot.sentences.map { sentence, chunks in
            SentenceData(sentence: sentence, chunks: chunks.map { ChunkData(chunk: $0) })
        }
        if let existing = scriptData, existing.sentences != sentences {
            audioService.stop()
            interactionState.clearAllHiddenStates()
        }
        if updateTitle { currentTitle = snapshot.script.title }
        scriptData = ScriptData(title: currentTitle, sentences: sentences)
    }
    
    // MARK: - User Intents & UI Handlers

    func saveTitle(_ title: String) async {
        guard scriptData != nil, !isSavingTitle, !title.isEmpty, title != currentTitle else { return }
        isSavingTitle = true
        showsTitleSaveError = false
        defer {
            isSavingTitle = false
            // 저장 전에 만들어진 관찰 결과가 저장 후 제목을 되돌리지 못하게 합니다.
            if observationID != nil, !scriptWasDeleted { startObserving() }
        }

        do {
            try await scriptService.updateScriptTitle(scriptId: scriptId, newTitle: title)
            guard !scriptWasDeleted else { return }
            titleSaveRevision += 1
            currentTitle = title
            scriptData?.title = title
            failedTitleDraft = nil
        } catch {
            guard !scriptWasDeleted else { return }
            AppLog.database.error("스크립트 제목 저장 실패")
            failedTitleDraft = title
            showsTitleSaveError = true
        }
    }
    
    func endTitleEditing() {
        uiState.isTitleEditing = false
    }
    
    func toggleChunkMode() {
        guard !isSinglePlaybackActive else {
            showToaster(message: "부분 재생 중에는 모드를 변경할 수 없습니다")
            return
        }
        
        uiState.isChunkMode.toggle()
        
        interactionState.clearAllHiddenStates()
        
        let message = uiState.isChunkMode ? "청크 모드" : "문장 모드"
        showToaster(message: message)
    }
    
    func setFunctionMode(_ newMode: FunctionMode) {
        guard newMode != .read || !isFullPlaybackActive else {
            showToaster(message: "전체 재생 중에는 부분 재생을 사용할 수 없습니다")
            return
        }
        
        uiState.funcMode = newMode
        
        if uiState.funcMode == .read {
            interactionState.clearAllHiddenStates()
        }
        
        switch newMode {
        case .hide:
            showToaster(message: "탭하여 가리기")
        case .read:
            showToaster(message: "탭하여 재생하기")
        }
    }
    
    func toggleKoreanVisibility() {
        uiState.isKoreanVisible.toggle()
        
        let message = uiState.isKoreanVisible ? "번역 보기" : "번역 숨기기"
        showToaster(message: message)
    }
    
    // MARK: Playback Controls
    
    func stopPlayback() {
        audioService.stop()
    }
    
    /// 전체 재생을 시작하거나 정지합니다. 부분 재생 중에는 시작하지 않습니다.
    func togglePlayStop() {
        if isFullPlaybackActive {
            audioService.stop()
            return
        }
        
        guard !isSinglePlaybackActive else {
            showToaster(message: "부분 재생 중에는 전체 재생을 사용할 수 없습니다")
            return
        }
        guard let scriptData else { return }
        
        uiState.funcMode = .hide
        audioService.playAll(sentences: scriptData.sentences)
    }
    
    func togglePauseResume() {
        guard isFullPlaybackActive else { return }
        
        if audioService.isPaused {
            audioService.resume()
        } else {
            audioService.pause()
        }
    }
    
    // MARK: Modal
    
    /// 피드백 화면은 재생을 정지한 뒤 표시합니다. 단어장 오버레이는 재생에 영향을 주지 않습니다.
    func presentFeedbackModal() {
        audioService.stop()
        uiState.showFeedbackModal = true
    }
    
    // MARK: Script Interaction
    
    func handleChunkTap(chunk: ChunkData, identifier: ChunkIdentifier) {
        if uiState.funcMode == .hide {
            interactionState.toggleHiddenState(in: &interactionState.hiddenEngChunks, for: identifier)
        } else {
            if audioService.currentPlaybackID == .chunk(identifier) {
                audioService.stop()
            } else {
                audioService.play(text: chunk.englishText, id: .chunk(identifier))
            }
        }
    }
    
    func handleSentenceTap(sentence: SentenceData) {
        if uiState.funcMode == .hide {
            interactionState.toggleHiddenState(in: &interactionState.hiddenEngSentences, for: sentence.orderIndex)
        } else {
            if audioService.currentPlaybackID == .sentence(sentence.orderIndex) {
                audioService.stop()
            } else {
                audioService.play(text: sentence.englishText, id: .sentence(sentence.orderIndex))
            }
        }
    }
    
    // MARK: - View State Logic
    
    func isChunkHidden(_ identifier: ChunkIdentifier) -> Bool {
        return interactionState.hiddenEngChunks.contains(identifier)
    }
    
    func isSentenceHidden(_ index: Int) -> Bool {
        return interactionState.hiddenEngSentences.contains(index)
    }
    
    // MARK: - Toaster Logic
    
    /// 토스터 메시지를 2초간 표시
    func showToaster(message: String, duration: TimeInterval = 2.0) {
        toasterTask?.cancel()
        
        uiState.toasterMessage = message
        
        toasterTask = Task {
            do {
                try await Task.sleep(for: .seconds(duration))
                
                if uiState.toasterMessage == message {
                    uiState.toasterMessage = nil
                }
            } catch {
                // Task가 취소(새 토스터가 호출되면)되었을 때 이전 토스터의 숨김 타이머를 조용히 무시하고 종료
            }
        }
    }
    
    // MARK: - Data Fetching
    
    /// 이전 로딩을 취소하고 새 로딩을 시작합니다. (진입·다시 시도)
    @MainActor
    func startLoading(observe: Bool = false) {
        guard !scriptWasDeleted else { return }
        loadTask?.cancel()
        loadTask = Task { await loadScriptById() }
        if observe || observationID != nil { startObserving() }
    }
    
    /// 진행 중인 로딩의 소유권을 종료합니다. 이후 도착하는 결과는 상태에 반영되지 않습니다.
    @MainActor
    func cancelLoading() {
        loadTask?.cancel()
        loadTask = nil
        activeLoadID = nil
        isLoadingScript = false
    }
    
    @MainActor
    func loadScriptById() async {
        let loadID = UUID()
        activeLoadID = loadID
        isLoadingScript = true
        currentError = nil
        
        let maxRetries = 2
        
        defer {
            if activeLoadID == loadID {
                activeLoadID = nil
                isLoadingScript = false
            }
        }
        
        func isActive() -> Bool {
            activeLoadID == loadID && !Task.isCancelled
        }
        
        for attempt in 0...maxRetries {
            do {
                let titleRevisionAtFetch = titleSaveRevision
                let fetchedData = try await scriptService.fetchScriptWithSentencesAndChunks(id: scriptId)
                guard isActive() else { return }
                
                // 제목 커밋보다 먼저 시작한 조회가 저장된 제목을 덮지 않도록 합니다.
                apply(fetchedData, updateTitle: titleRevisionAtFetch == titleSaveRevision && !isSavingTitle)
                
                currentError = nil
                await recordVisitIfNeeded()
                return
                
            } catch let error as ScriptRepositoryError where error.isNotFoundError {
                guard isActive() else { return }
                let message = "스크립트를 불러오는데 실패했습니다: \(scriptId)번 스크립트를 찾을 수 없습니다."
                currentError = .dataNotFound(message)
                self.currentTitle = "스크립트 없음"
                return
                
            } catch {
                guard isActive() else { return }
                let appError = error.toAppError()
                
                if !appError.isRetryable || attempt == maxRetries {
                    currentError = appError
                    self.currentTitle = "스크립트 오류"
                    return
                }
                
                let delaySeconds = UInt64(pow(2, Double(attempt)))
                do {
                    try await Task.sleep(nanoseconds: delaySeconds * 1_000_000_000)
                } catch {
                    return
                }
                guard isActive() else { return }
            }
        }
    }

    private func recordVisitIfNeeded() async {
        guard visit == .pending else { return }
        visit = .recorded
        await recordVisit()
    }

    private func recordVisit() async {
        guard !scriptWasDeleted else { return }
        do {
            try await scriptService.updateLastViewedAt(forScriptId: scriptId)
        } catch {
            AppLog.database.error("스크립트 최근 열람 시각 저장 실패")
        }
    }
}
