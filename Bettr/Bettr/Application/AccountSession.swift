import Foundation
import GRDB
import Observation

/// 한 장면의 홈·입력·라우팅은 계정이 바뀌면 함께 폐기합니다.
@MainActor
final class AccountScene {
    let home: HomeListModel
    let importer: HomeImportModel
    let router = NavigationRouter()

    // iOS 26.2에서 중첩된 MainActor 객체를 동기 해제할 때의 런타임 오류를 우회합니다.
    nonisolated deinit {}

    init(composition: AppComposition) {
        home = composition.makeHomeListModel()
        importer = composition.makeHomeImportModel()
    }

    func invalidate() {
        home.invalidate()
        importer.cancel()
        router.reset()
    }

    func suspend() {
        home.stopObserving()
        importer.cancel()
        router.reset()
    }
}

@MainActor
@Observable
final class AccountSession {
    let id = UUID()
    let composition: AppComposition
    private let database: AppDatabase?
    private var scenes: [ObjectIdentifier: AccountScene] = [:]
    private var active = true
    private var cancellationActions: [UUID: () -> Void] = [:]

    nonisolated deinit {}

    init(composition: AppComposition, database: AppDatabase? = nil) {
        self.composition = composition
        self.database = database
    }

    func register(_ scene: AccountScene) {
        guard active else { scene.invalidate(); return }
        scenes[ObjectIdentifier(scene)] = scene
    }

    var isActive: Bool { active }

    func unregister(_ scene: AccountScene) {
        if active { scene.suspend() } else { scene.invalidate() }
        scenes.removeValue(forKey: ObjectIdentifier(scene))
    }

    func onInvalidation(_ action: @escaping () -> Void) -> UUID? {
        guard active else { action(); return nil }
        let id = UUID()
        cancellationActions[id] = action
        return id
    }

    func removeInvalidation(_ id: UUID?) {
        guard let id else { return }
        cancellationActions.removeValue(forKey: id)
    }

    func invalidate() throws {
        active = false
        let actions = Array(cancellationActions.values)
        cancellationActions.removeAll()
        let oldScenes = Array(scenes.values)
        scenes.removeAll()
        actions.forEach { $0() }
        oldScenes.forEach { $0.invalidate() }
        composition.stop()
        // close는 이미 큐에 들어간 트랜잭션을 기다리고 이후 작업을 거부합니다.
        try database?.dbQueue.close()
    }
}

/// 네트워크 불가만으로 전환하지 않습니다. 외부 계정 제공자가 명시적으로 전환을 요청합니다.
@MainActor
@Observable
final class AccountSessionController {
    private(set) var session: AccountSession?
    private(set) var failed = false
    private(set) var failedURL: URL?
    private(set) var failureMessage: String?
    private let store: AccountStore
    private let makeComposition: (AppDatabase) throws -> AppComposition
    private var target: LocalAccount?
    private var claimOnRetry = false
    private var pendingInvalidation: AccountSession?

    nonisolated deinit {}

    init(store: AccountStore, makeComposition: @escaping (AppDatabase) throws -> AppComposition = AppComposition.live) {
        self.store = store
        self.makeComposition = makeComposition
    }

    func start() {
        guard session == nil, !failed else { return }
        do {
            target = try store.selectedAccount()
            claimOnRetry = try store.pendingClaim() != nil
            retry()
        } catch {
            target = nil
            failed = true
            failedURL = store.legacyURL
            failureMessage = nil
        }
    }

    /// 첫 로컬 데이터 귀속은 호출자가 명시적으로 선택한 경우에만 허용합니다.
    func switchAccount(to account: LocalAccount, claimLocalData: Bool = false) {
        do {
            if let session {
                pendingInvalidation = session
                self.session = nil
            }
            target = account
            claimOnRetry = claimLocalData
            failedURL = nil
            failureMessage = nil
            let pending = try store.pendingClaim()
            if case .account(let id) = account, claimLocalData || pending == id {
                claimOnRetry = true
                store.beginClaim(id)
            } else {
                store.saveSelection(account)
            }
            try pendingInvalidation?.invalidate()
            pendingInvalidation = nil
            retry()
        } catch {
            failed = true
            AppLog.database.error("계정 저장소 전환 실패")
        }
    }

    func retry() {
        guard session == nil else { return }
        guard let target else { failed = false; start(); return }
        do {
            if let previous = pendingInvalidation {
                try previous.invalidate()
                pendingInvalidation = nil
            }
            if claimOnRetry {
                guard case .account(let id) = target else { throw AccountStoreError.invalidAccount }
                store.beginClaim(id)
                failedURL = store.legacyURL
                try store.claimLocalData(for: id)
                claimOnRetry = false
            }
            failedURL = store.legacyURL
            if case .local = target {
                // 소유자가 있는 레거시 파일을 로컬 저장소로 재사용하지 않습니다.
                _ = try store.databaseURL(for: target)
            }
            // 귀속이 완료된 뒤 전환 의도를 기록하여 재시작 시 이전 계정을 열지 않습니다.
            store.saveSelection(target)
            failedURL = try store.databaseURL(for: target)
            let database = try store.open(target)
            let composition = try makeComposition(database)
            session = AccountSession(composition: composition, database: database)
            failed = false
            failedURL = nil
            failureMessage = nil
        } catch {
            failed = true
            AppLog.database.error("계정 저장소 열기 실패")
            switch error as? AccountStoreError {
            case .destinationAlreadyExists:
                failureMessage = "계정에 저장된 데이터가 있어 기존 로컬 데이터를 자동으로 합칠 수 없습니다. 데이터는 그대로 보존됩니다."
            case .localDataAlreadyOwned:
                failureMessage = "기존 로컬 데이터는 이미 다른 계정에 연결되어 있습니다. 데이터는 그대로 보존됩니다."
            default:
                failureMessage = nil
            }
        }
    }

    func restore() {
        guard let failedURL else { return }
        do {
            try AppDatabase.restoreBackup(at: failedURL)
            retry()
        } catch {
            failed = true
            failureMessage = nil
            AppLog.database.error("계정 저장소 복원 실패")
        }
    }
}
