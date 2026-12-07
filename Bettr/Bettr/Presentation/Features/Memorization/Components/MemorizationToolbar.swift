//
//  MemorizationToolbar.swift
//  Bettr
//
//  Created by 길정수 on 10/29/25.
//

import SwiftUI

enum FunctionMode {
    case hide   // 가리기
    case read   // 재생
}

struct MemorizationToolbar: ToolbarContent {
    
    @Bindable var viewModel: MemorizationViewModel
    let showEditIcon: Bool
    
    @Namespace private var modeAnimation
    
    var body: some ToolbarContent {
        // 타이틀
        ToolbarItem(placement: .principal) {
            EditableTitle(
                title: viewModel.currentTitle,
                showEditIcon: showEditIcon,
                isEditing: $viewModel.uiState.isTitleEditing,
                onCommit: { title in
                    Task { await viewModel.saveTitle(title) }
                }
            )
            .disabled(viewModel.isLoadingScript || viewModel.currentError != nil || viewModel.isSavingTitle)
        }
        
        topToolbarItems
        
        bottomToolbarItems
    }
    
    
    @ToolbarContentBuilder
    private var topToolbarItems: some ToolbarContent {
        // 스크립트 모드 (문장/분할)
        ToolbarItem {
            Button(action: {
                viewModel.toggleChunkMode()
            }) {
                Image(systemName: viewModel.uiState.isChunkMode ? "text.word.spacing": "text.justify")
                    .toolbarButtonStyle(
                        viewModel.isSinglePlaybackActive
                        ? .disabled
                        : (viewModel.uiState.isChunkMode ? .emphasized : .normal)
                    )
            }
        }
        
        ToolbarSpacer(.flexible)
        
        // 기능 모드 (Hide/Read)
        ToolbarItemGroup {
            Button(action: {
                viewModel.setFunctionMode(.hide)
            }) {
                Image(systemName: "eye.slash")
                    .toolbarButtonStyle(viewModel.uiState.funcMode == .hide ? .normal : .disabled)
            }
            
            Button(action: {
                viewModel.setFunctionMode(.read)
            }) {
                Image(systemName: "speaker.wave.2")
                    .toolbarButtonStyle(viewModel.uiState.funcMode == .read ? .normal : .disabled)
            }
        }
        
        ToolbarSpacer(.flexible)
        
        // 한국어 토글
        ToolbarItem {
            Button(action: {
                viewModel.toggleKoreanVisibility()
            }) {
                Text("한")
                    .toolbarButtonStyle(viewModel.uiState.isKoreanVisible ? .emphasized : .normal)
            }
        }
        
        ToolbarSpacer(.flexible)
        
        // 단어장
        ToolbarItem {
            Button(action: {
                viewModel.uiState.showWordList.toggle()
            }) {
                Image(systemName: "character.book.closed")
                    .toolbarButtonStyle(viewModel.uiState.showWordList ? .emphasized : .normal)
            }
        }
    }
    
    @ToolbarContentBuilder
    private var bottomToolbarItems: some ToolbarContent {
        ToolbarItemGroup(placement: .bottomBar) {
            // 왼쪽 버튼 (재생/일시정지/정지)
            playbackControls
            
            Spacer()
            
            // 오른쪽 버튼 (피드백)
            feedbackButton
        }
    }
    
    @ViewBuilder
    private var playbackControls: some View {
        if viewModel.isFullPlaybackActive {
            ControlGroup {
                Button(action: {
                    viewModel.togglePauseResume()
                }) {
                    Image(systemName: viewModel.isPlaybackPaused ? "play.fill" : "pause.fill")
                        .foregroundStyle(.secondaryBlue700)
                }
                
                Button(action: {
                    viewModel.togglePlayStop()
                }) {
                    Image(systemName: "stop.fill")
                        .foregroundStyle(.secondaryBlue700)
                }
            }
        } else {
            Button(action: {
                viewModel.togglePlayStop()
            }) {
                Image(systemName: "play.fill")
                    .toolbarButtonStyle(viewModel.isSinglePlaybackActive ? .disabled : .normal)
            }
        }
    }
    
    private var feedbackButton: some View {
        Button(action: {
            viewModel.presentFeedbackModal()
        }) {
            Image(systemName: "chart.line.text.clipboard")
        }
    }
}
