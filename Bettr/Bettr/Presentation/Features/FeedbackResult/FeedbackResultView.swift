//
//  FeedbackResultView.swift
//  Bettr
//
//  Created by 길정수 on 10/30/25.
//

import SwiftUI

struct FeedbackResultView: View {
    @Environment(AccountSession.self) private var accountSession
    @State private var viewModel: FeedbackResultViewModel
    @State private var loadRequest = 0
    @State private var invalidationID: UUID?
    
    init(viewModel: FeedbackResultViewModel) {
        _viewModel = State(initialValue: viewModel)
    }
    
    var body: some View {
        VStack {
            if viewModel.isLoading { // 로딩
                ProgressView()
            } else if let error = viewModel.currentError { // 에러
                ErrorView(error: error) {
                    loadRequest += 1
                }
            } else if let resultModel = viewModel.resultModel { // 성공
                FeedbackResultDisplayView(model: resultModel)
            } else {
                // 예외 케이스: 로딩도 아니고, 에러도 아닌데, 데이터도 없는 경우
                ErrorView(error: .unknown("데이터를 불러오지 못했습니다.")) {
                    loadRequest += 1
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden()
        .cancelToolbar()
        .task(id: loadRequest) {
            if accountSession.isActive { await viewModel.loadFeedbackData() }
        }
        .onAppear { invalidationID = accountSession.onInvalidation { viewModel.cancelLoading() } }
        .onDisappear {
            viewModel.cancelLoading()
            accountSession.removeInvalidation(invalidationID)
            invalidationID = nil
        }
    }
}
