//
//  FeedbackHistoryView.swift
//  Bettr
//
//  Created by 길정수 on 11/20/25.
//

import SwiftUI
import Charts

struct FeedbackHistoryView: View {
    
    @Environment(NavigationRouter.self) private var modalRouter
    @Environment(AccountSession.self) private var accountSession
    @Environment(\.dismiss) var modalDismiss
    
    @State var viewModel: FeedbackHistoryViewModel
    @State private var invalidationID: UUID?

    private let makeRecording: @MainActor (Int64, String, [String]) -> RecordingView
    private let makeFeedbackResult: @MainActor (Int64, Bool) -> FeedbackResultView

    init(
        viewModel: FeedbackHistoryViewModel,
        makeRecording: @escaping @MainActor (Int64, String, [String]) -> RecordingView,
        makeFeedbackResult: @escaping @MainActor (Int64, Bool) -> FeedbackResultView
    ) {
        _viewModel = State(initialValue: viewModel)
        self.makeRecording = makeRecording
        self.makeFeedbackResult = makeFeedbackResult
    }
    
    var body: some View {
        
        @Bindable var modalRouter = modalRouter
        
        NavigationStack(path: $modalRouter.path) {
            Group {
                if viewModel.isLoading { // 로딩
                    ProgressView()
                } else if let error = viewModel.currentError { // 에러
                    ErrorView(error: error) {
                        viewModel.retryLoadData()
                    }
                } else if viewModel.feedbackHistoryData != nil { // 성공
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: 16) {
                            FeedbackStatisticsCard(viewModel: viewModel, layoutMode: .full)
                                .frame(maxWidth: 474)
                            FeedbackHistoryCard(viewModel: viewModel)
                        }
                        .safeAreaPadding(.horizontal, 84)
                        
                        VStack(spacing: 16) {
                            FeedbackStatisticsCard(viewModel: viewModel, layoutMode: .compact)
                            FeedbackHistoryCard(viewModel: viewModel)
                        }
                        .safeAreaPadding(.horizontal, 84)
                    }
                } else { // 예외 케이스: 로딩도 아니고, 에러도 아닌데, 데이터도 없는 경우
                    ErrorView(error: .unknown("데이터를 불러오지 못했습니다.")) {
                        viewModel.retryLoadData()
                    }
                }
            }
            .safeAreaPadding(.top, 24)
            .safeAreaPadding(.bottom, 48)
            .environment(\.modalDismiss, modalDismiss)
            .navigationBarTitleDisplayMode(.inline)
            .cancelToolbar(isXmark: true)
            .onAppear {
                invalidationID = accountSession.onInvalidation { viewModel.onDisappear() }
                if accountSession.isActive { viewModel.onAppear() }
            }
            .onDisappear {
                viewModel.onDisappear()
                accountSession.removeInvalidation(invalidationID)
                invalidationID = nil
            }
            .navigationDestination(for: ModalRoute.self) { route in
                navigationDestinationView(route)
            }
        }
    }
    
    @ViewBuilder
    private func navigationDestinationView(_ route: ModalRoute) -> some View {
        switch route {
        case .recording(let scriptId, let scriptTitle, let sentences):
            makeRecording(scriptId, scriptTitle, sentences)
            
        case .feedbackResult(let summaryId, let fromRecording):
            makeFeedbackResult(summaryId, fromRecording)
                .environment(\.modalDismiss, fromRecording ? modalDismiss : nil)
        }
    }
}
