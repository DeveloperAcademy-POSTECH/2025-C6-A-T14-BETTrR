//
//  EditableTitle.swift
//  Bettr
//
//  Created by 길정수 on 11/8/25.
//

import SwiftUI

/// 툴바 내 편집 가능한 제목
/// 제목에 대해 20자 제한을 둠
struct EditableTitle: View {
    let title: String
    let showEditIcon: Bool
    
    @Binding var isEditing: Bool
    let onCommit: (String) -> Void

    @State private var originalTitle: String?
    @State private var editedTitle: String = ""
    @FocusState private var isFocused: Bool

    private var titleInput: Binding<String> {
        Binding(
            get: { editedTitle },
            set: { editedTitle = String($0.prefix(20)) }
        )
    }
    
    var body: some View {
        Group {
            if isEditing {
                // --- 수정 중일 때 ---
                HStack(spacing: 8) {
                    TextField(
                        "",
                        text: titleInput,
                        prompt: Text("제목을 입력하세요")
                            .foregroundStyle(.normalGray600)
                    )
                    .foregroundStyle(.normalBlack900)
                    .textFieldStyle(.plain)
                    .focused($isFocused)
                    .onSubmit { saveAndExit() }
                    
                    // 텍스트가 있을 때만 X 버튼 표시
                    if !editedTitle.isEmpty {
                        Button(action: {
                            editedTitle = ""
                        }) {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(.primaryBlue300)
                        }
                    }
                }
                .frame(minWidth: 200)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(.primaryBlue50)
                }
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .onAppear {
                    isFocused = true
                }
            } else {
                // --- 수정 중이 아닐 때 ---
                HStack(alignment: .center, spacing: 4) {
                    Text(title)
                        .foregroundStyle(.normalBlack900)
                    
                    if showEditIcon {
                        Image(systemName: "pencil.line")
                            .font(.system(size: 11))
                            .fontWeight(.black)
                            .foregroundStyle(.primaryBlue300)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture(perform: beginEditing)
            }
        }
        .onChange(of: isEditing) {
            if !isEditing { saveAndExit() }
        }
        .onChange(of: isFocused) {
            if isEditing && !isFocused {
                saveAndExit()
            }
        }
    }
    private func beginEditing() {
        originalTitle = title
        editedTitle = title
        isEditing = true
    }

    private func saveAndExit() {
        guard let originalTitle else { return }
        self.originalTitle = nil
        isEditing = false
        isFocused = false
        if !editedTitle.isEmpty && editedTitle != originalTitle {
            onCommit(editedTitle)
        }
    }
}
