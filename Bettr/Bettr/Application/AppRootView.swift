import SwiftUI

/// DB 실패를 종료 대신 사용자에게 전달하고 명시적인 복구만 허용합니다.
@MainActor
struct AppRootView: View {
    @State private var composition: AppComposition?
    @State private var failed = false
    @State private var confirmingRestore = false

    var body: some View {
        Group {
            if let composition {
                ContentView(composition: composition)
            } else if failed {
                VStack(spacing: 16) {
                    Text("저장된 데이터를 열 수 없습니다.")
                        .font(.headline)
                    Text("데이터를 삭제하지 않았습니다. 다시 시도해 주세요.")
                    Button("다시 시도") { open() }
                    if !AppLaunchContext.usesIsolatedDependencies,
                       FileManager.default.fileExists(atPath: AppDatabase.backupURL(for: AppDatabase.defaultDatabaseURL()).path) {
                        Button("마이그레이션 전 백업 복원") { confirmingRestore = true }
                    }
                }
                .confirmationDialog("백업을 복원하시겠어요?", isPresented: $confirmingRestore) {
                    Button("복원", role: .destructive) { restore() }
                    Button("취소", role: .cancel) {}
                } message: {
                    Text("마이그레이션 전 데이터로 되돌립니다. 이후 변경 사항은 사라질 수 있습니다.")
                }
            } else {
                ProgressView()
            }
        }
        .task { if composition == nil && !failed { open() } }
    }

    private func open() {
        do {
            composition = try AppLaunchContext.makeComposition()
            failed = false
        } catch {
            AppLog.database.fault("데이터베이스 초기화 실패")
            failed = true
        }
    }

    private func restore() {
        do {
            try AppDatabase.restoreBackup(at: AppDatabase.defaultDatabaseURL())
            open()
        } catch {
            AppLog.database.fault("데이터베이스 복원 실패")
            failed = true
        }
    }
}
