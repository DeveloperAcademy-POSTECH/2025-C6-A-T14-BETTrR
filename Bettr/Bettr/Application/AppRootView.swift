import SwiftUI

/// DB 실패를 종료 대신 사용자에게 전달하고 명시적인 복구만 허용합니다.
@MainActor
struct AppRootView: View {
    let accounts: AccountSessionController
    @State private var isolatedSession: AccountSession?
    @State private var isolatedFailed = false
    @State private var confirmingRestore = false

    var body: some View {
        Group {
            if let session = AppLaunchContext.usesIsolatedDependencies ? isolatedSession : accounts.session {
                ContentView(session: session).id(session.id)
            } else if isolatedFailed || accounts.failed {
                VStack(spacing: 16) {
                    Text("저장된 데이터를 열 수 없습니다.")
                        .font(.headline)
                    Text(accounts.failureMessage ?? "데이터를 삭제하지 않았습니다. 다시 시도해 주세요.")
                    Button("다시 시도") { open() }
                    if !AppLaunchContext.usesIsolatedDependencies,
                       let url = accounts.failedURL,
                       FileManager.default.fileExists(atPath: AppDatabase.backupURL(for: url).path) {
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
        .task { open() }
    }

    private func open() {
        if AppLaunchContext.usesIsolatedDependencies {
            guard isolatedSession == nil else { return }
            do {
                isolatedSession = AccountSession(composition: try PreviewComposition.make())
                isolatedFailed = false
            } catch {
                isolatedFailed = true
            }
        } else if accounts.failed {
            accounts.retry()
        } else {
            accounts.start()
        }
    }

    private func restore() {
        accounts.restore()
    }
}
