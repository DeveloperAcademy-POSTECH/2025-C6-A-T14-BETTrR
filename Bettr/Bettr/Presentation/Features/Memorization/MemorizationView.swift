//
//  MemorizationView.swift
//  Bettr
//
//  Created by 길정수 on 10/29/25.
//
import SwiftUI

struct MemorizationView: View {
    @Environment(NavigationRouter.self) private var router
    @Environment(AccountSession.self) private var accountSession
    
    @State var viewModel: MemorizationViewModel
    @State var wordListViewModel: WordListViewModel
    @State private var modalRouter = NavigationRouter()
    @State private var wordLoadRequest = 0
    @State private var invalidationID: UUID?
    
    private let makeFeedbackHistory: @MainActor () -> FeedbackHistoryView

    private var audioService: any AudioPlaybackServiceProtocol {
        viewModel.audioService
    }
    
    init(
        viewModel: MemorizationViewModel,
        wordListViewModel: WordListViewModel,
        makeFeedbackHistory: @escaping @MainActor () -> FeedbackHistoryView
    ) {
        _viewModel = State(initialValue: viewModel)
        _wordListViewModel = State(initialValue: wordListViewModel)
        self.makeFeedbackHistory = makeFeedbackHistory
    }
    
    var body: some View {
        @Bindable var viewModel = viewModel

        ZStack {
            contentView
            
            // 단어장 뷰
            if viewModel.uiState.showWordList {
                WordListOverlay(
                    showWordList: $viewModel.uiState.showWordList,
                    viewModel: wordListViewModel,
                    onRetry: { wordLoadRequest += 1 }
                )
            }
            
            // 토스터
            toasterOverlay
        }
        .onTapGesture {
            viewModel.endTitleEditing()
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            MemorizationToolbar(viewModel: viewModel, showEditIcon: true)
        }
        .fullScreenCover(isPresented: $viewModel.uiState.showFeedbackModal) {
            makeFeedbackHistory()
                .environment(modalRouter)
        }
        .onAppear {
            if invalidationID == nil {
                invalidationID = accountSession.onInvalidation {
                    wordListViewModel.cancelLoading()
                    viewModel.onDisappear()
                    viewModel.uiState.showFeedbackModal = false
                    modalRouter.reset()
                }
            }
            guard accountSession.isActive else { return }
            viewModel.onAppear()
            if viewModel.scriptWasDeleted { router.reset() }
        }
        .task(id: wordLoadRequest) {
            if accountSession.isActive { await wordListViewModel.loadWords() }
        }
        .onDisappear {
            wordListViewModel.cancelLoading()
            viewModel.onDisappear(keepObserving: viewModel.uiState.showFeedbackModal)
            if !viewModel.uiState.showFeedbackModal {
                accountSession.removeInvalidation(invalidationID)
                invalidationID = nil
            }
        }
        .onChange(of: viewModel.scriptWasDeleted) { _, deleted in
            guard deleted else { return }
            wordListViewModel.cancelLoading()
            modalRouter.reset()
            router.reset()
        }
        .onChange(of: viewModel.uiState.showFeedbackModal) { _, showing in
            if !showing { modalRouter.reset() }
        }
        .alert("제목을 저장하지 못했습니다", isPresented: $viewModel.showsTitleSaveError, presenting: viewModel.failedTitleDraft) { draft in
            Button("다시 저장") {
                Task { await viewModel.saveTitle(draft) }
            }
            Button("닫기", role: .cancel) {}
        } message: { draft in
            Text("입력한 제목 ‘\(draft)’을 다시 저장할 수 있습니다.")
        }
        .animation(.easeInOut, value: viewModel.uiState.showWordList)
        .animation(.easeOut(duration: 0.2), value: viewModel.uiState.toasterMessage)
    }
    
    /// 메인 콘텐츠 뷰
    @ViewBuilder
    private var contentView: some View {
        if viewModel.isLoadingScript { // 로딩
            ProgressView()
        } else if let error = viewModel.currentError { // 에러
            ErrorView(error: error) {
                viewModel.startLoading(observe: true) // 다시 시도
            }
        } else if viewModel.scriptData != nil { // 성공
            successView
        } else { // 예외 케이스: 로딩도 아니고, 에러도 아닌데, 데이터도 없는 경우
            ErrorView(error: .unknown("데이터를 불러오지 못했습니다.")) {
                viewModel.startLoading(observe: true)
            }
        }
    }
    
    /// 성공 뷰
    private var successView: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 24) {
                    if viewModel.uiState.isChunkMode {
                        ChunkModeView(viewModel: viewModel, audioService: audioService)
                    } else {
                        SentenceModeView(viewModel: viewModel, audioService: audioService)
                    }
                }
                .padding(.horizontal, 80)
                .padding(.top, 36)
                .padding(.bottom, 48)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onChange(of: audioService.currentMultiSentenceIndex) { _, newIndex in
                if let newIndex {
                    withAnimation {
                        proxy.scrollTo(newIndex, anchor: .top)
                    }
                }
            }
        }
    }
    
    /// 토스터 오버레이 뷰
    @ViewBuilder
    private var toasterOverlay: some View {
        VStack {
            Spacer()
            
            if let message = viewModel.uiState.toasterMessage {
                ToasterView(message: message)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .allowsHitTesting(viewModel.uiState.toasterMessage != nil)
    }
}
