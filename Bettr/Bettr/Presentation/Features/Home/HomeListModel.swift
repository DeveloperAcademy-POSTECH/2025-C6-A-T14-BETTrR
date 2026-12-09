import Foundation
import Observation

/// 한 scene의 홈 목록을 소유합니다. 인프라는 생성하지 않고 주입된 계약만 사용합니다.
@MainActor
@Observable
final class HomeListModel {
    // iOS 26.2에서 중첩된 MainActor 객체를 동기 해제할 때의 런타임 오류를 우회합니다.
    nonisolated deinit {}

    private(set) var scripts: [Script]?
    private(set) var isLoading = false
    private(set) var isDeleting = false
    private(set) var errorMessage: String?
    private var deletionErrorMessage: String?

    private let scriptService: any HomeScriptServicing
    private var activeRequestID: UUID?
    private var observation: ScriptObservation?
    private var observationID: UUID?
    private var wantsObservation = false
    private var isInvalidated = false

    init(scriptService: any HomeScriptServicing) {
        self.scriptService = scriptService
    }

    func startObserving() {
        guard !isInvalidated else { return }
        wantsObservation = true
        if !isDeleting { restartObservation() }
    }

    private func restartObservation() {
        observationID = nil
        observation?.cancel()
        observation = nil
        isLoading = scripts == nil
        errorMessage = deletionErrorMessage
        let id = UUID()
        observationID = id
        activeRequestID = nil
        observation = scriptService.observeScripts { [weak self] scripts in
            guard let self, self.observationID == id, !self.isDeleting else { return }
            // 관찰 결과보다 먼저 시작한 수동 조회가 최신 목록을 덮지 못하게 합니다.
            self.activeRequestID = nil
            self.isLoading = false
            self.errorMessage = self.deletionErrorMessage
            self.scripts = scripts.sorted { $0.lastViewedAt > $1.lastViewedAt }
        } onError: { [weak self] _ in
            guard let self, self.observationID == id else { return }
            self.isLoading = false
            self.errorMessage = "스크립트 목록을 불러오지 못했습니다. 다시 시도해 주세요."
        }
    }

    func stopObserving() {
        wantsObservation = false
        observationID = nil
        observation?.cancel()
        observation = nil
        activeRequestID = nil
        isLoading = false
    }

    func invalidate() {
        isInvalidated = true
        stopObserving()
        scripts = nil
        deletionErrorMessage = nil
        errorMessage = nil
    }

    func refresh() async {
        guard !isInvalidated, !isDeleting, !Task.isCancelled else { return }
        deletionErrorMessage = nil
        if wantsObservation {
            restartObservation()
            return
        }
        await loadScripts()
    }

    private func loadScripts() async {
        guard !Task.isCancelled else { return }
        let requestID = UUID()
        activeRequestID = requestID
        isLoading = true
        errorMessage = nil
        defer {
            if activeRequestID == requestID {
                activeRequestID = nil
                isLoading = false
            }
        }

        do {
            let fetched = try await scriptService.fetchAllScripts()
            try Task.checkCancellation()
            guard activeRequestID == requestID else { return }
            scripts = fetched.sorted { $0.lastViewedAt > $1.lastViewedAt }
        } catch {
            guard activeRequestID == requestID, !Task.isCancelled,
                  !(error is CancellationError) else { return }
            AppLog.database.error("스크립트 목록 새로고침 실패")
            errorMessage = "스크립트 목록을 불러오지 못했습니다. 다시 시도해 주세요."
        }
    }

    func deleteScript(id: Int64) async {
        guard !isInvalidated, !isDeleting, !Task.isCancelled else { return }
        // 삭제 전에 시작된 조회가 나중에 완료되어도 삭제한 카드를 복원하지 않습니다.
        activeRequestID = nil
        isLoading = false
        isDeleting = true
        errorMessage = nil
        deletionErrorMessage = nil
        let deletionStartedWhileObserving = wantsObservation
        if wantsObservation {
            observationID = nil
            observation?.cancel()
            observation = nil
        }
        defer {
            isDeleting = false
            if wantsObservation { restartObservation() }
        }

        do {
            try await scriptService.deleteScript(id: id)
            guard !isInvalidated else { return }
            // DB 삭제 성공은 이후 조회 실패나 취소와 무관하게 목록에 반영합니다.
            scripts?.removeAll { $0.id == id }
            if !deletionStartedWhileObserving { await loadScripts() }
        } catch {
            guard !isInvalidated, !Task.isCancelled, !(error is CancellationError) else { return }
            AppLog.database.error("스크립트 삭제 실패")
            deletionErrorMessage = "스크립트를 삭제하지 못했습니다. 다시 시도해 주세요."
            errorMessage = deletionErrorMessage
        }
    }
}
