import CloudKit
import SwiftUI

/// 用 iCloud 同步。資料放在其中一人的私人空間，另一人接受邀請後共用同一份。
@MainActor
final class CloudSync: ObservableObject {
    /// 免費的開發者帳號不能用 iCloud，所以先關閉。重新開啟的步驟在 README。
    static let isAvailable = false
    static let shared = CloudSync(store: Store())

    let store: Store
    @Published private(set) var isBusy = false
    @Published private(set) var lastSync: Date?
    @Published private(set) var problem: String?
    private var engine: CKSyncEngine?

    /// 沒有 iCloud 權限的版本一建立容器就會當掉，所以用到時才建立。
    var container: CKContainer { .default() }
    var isOn: Bool { store.cloud != nil }
    var isGuest: Bool { store.cloud?.zoneOwner != nil }
    private var database: CKDatabase { isGuest ? container.sharedCloudDatabase : container.privateCloudDatabase }

    init(store: Store) {
        self.store = store
        store.onLocalChange = { [weak self] in self?.queueChanges() }
    }

    /// app 啟動時呼叫；已經開啟同步就繼續。
    func resume() {
        guard Self.isAvailable, engine == nil, store.canSave, let cloud = store.cloud else { return }
        engine = CKSyncEngine(.init(database: database, stateSerialization: cloud.engine, delegate: self))
        if !isGuest && cloud.engine == nil {
            engine?.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: cloud.zoneID))])
        }
        queueChanges()
    }

    func turnOn() async {
        await run {
            try await checkAccount()
            // 換手機或重新安裝時，繼續用之前加入的共用資料。
            let shared = try await container.sharedCloudDatabase.allRecordZones()
                .first { $0.zoneID.zoneName == SyncState.zoneName }
            start(zoneOwner: shared?.zoneID.ownerName)
            try await exchange()
        }
    }

    func accept(_ metadata: CKShare.Metadata) async {
        let zone = metadata.share.recordID.zoneID
        guard Self.isAvailable, metadata.participantRole != .owner, zone.zoneName == SyncState.zoneName,
              store.cloud?.zoneOwner != zone.ownerName else { return }
        await run {
            try await checkAccount()
            _ = try await container.accept(metadata)
            start(zoneOwner: zone.ownerName)
            try await exchange()
        }
    }

    /// 停止同步，但這台手機的資料保留。
    func turnOff(because reason: String? = nil) {
        engine = nil
        store.stopCloud()
        lastSync = nil
        problem = reason
    }

    func syncNow() async {
        guard engine != nil else { return }
        await run { try await exchange() }
    }

    /// 取得邀請用的共享設定，第一次會建立。
    func share() async -> CKShare? {
        guard let zoneID = store.cloud?.zoneID else { return nil }
        var result: CKShare?
        await run {
            let id = CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: zoneID)
            if !isGuest { _ = try await database.save(CKRecordZone(zoneID: zoneID)) }
            do {
                result = try await database.record(for: id) as? CKShare
            } catch let error as CKError where error.code == .unknownItem && !isGuest {
                let share = CKShare(recordZoneID: zoneID)
                share[CKShare.SystemFieldKey.title] = "狗狗日誌"
                share.publicPermission = .none
                result = try await database.save(share) as? CKShare
            }
        }
        return result
    }

    private func start(zoneOwner: String?) {
        engine = nil
        store.startCloud(zoneOwner: zoneOwner)
        resume()
    }

    private func exchange() async throws {
        queueChanges()
        try await engine?.fetchChanges()
        try await engine?.sendChanges()
        if isOn { lastSync = .now }
    }

    private func run(_ work: () async throws -> Void) async {
        isBusy = true
        defer { isBusy = false }
        problem = nil
        do { try await work() } catch is CancellationError {} catch { problem = Self.describe(error) }
    }

    private func checkAccount() async throws {
        guard try await container.accountStatus() == .available else { throw CKError(.notAuthenticated) }
    }

    /// 重複加入同一筆沒有關係，引擎只會留一筆。
    private func queueChanges() {
        guard let engine, let cloud = store.cloud else { return }
        engine.state.add(pendingRecordZoneChanges: cloud.dirty.map { name, change in
            let id = CKRecord.ID(recordName: name, zoneID: cloud.zoneID)
            return change.deleted ? .deleteRecord(id) : .saveRecord(id)
        })
    }

    static func describe(_ error: Error) -> String {
        switch (error as? CKError)?.code {
        case .notAuthenticated: "請先到「設定」登入 iCloud，並允許「狗狗日誌」使用 iCloud。"
        case .networkUnavailable, .networkFailure: "目前沒有網路，連上後會自動同步。"
        case .quotaExceeded: "iCloud 空間不足（共用資料算在邀請人的空間裡）。"
        case .permissionFailure: "沒有修改共用資料的權限，請邀請人重新確認權限。"
        default: "iCloud 同步失敗：\(error.localizedDescription)"
        }
    }
}

extension CloudSync: CKSyncEngineDelegate {
    func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        // 已經換成別份資料時，忽略舊引擎的事件。
        guard syncEngine === engine else { return }
        switch event {
        case .stateUpdate(let update):
            store.changeCloudData { _, cloud in cloud.engine = update.stateSerialization }
        case .accountChange(let change):
            switch change.changeType {
            case .signOut, .switchAccounts: turnOff(because: "iCloud 帳號已變更，同步已停止。這台手機的資料還在。")
            default: break
            }
        case .fetchedDatabaseChanges(let changes):
            if changes.deletions.contains(where: { $0.zoneID == store.cloud?.zoneID }) { zoneIsGone() }
        case .fetchedRecordZoneChanges(let changes):
            store.receive(changes.modifications.map(\.record))
            store.receiveDeletions(changes.deletions.map(\.recordID.recordName))
            // 另一人傳過更新後，這台的提醒也要跟著改。
            await Reminders.reschedule(store.dogs)
        case .sentRecordZoneChanges(let sent):
            handle(sent)
        case .didFetchChanges, .didSendChanges:
            lastSync = .now
        default: break
        }
    }

    func nextRecordZoneChangeBatch(_ context: CKSyncEngine.SendChangesContext,
                                   syncEngine: CKSyncEngine) async -> CKSyncEngine.RecordZoneChangeBatch? {
        guard syncEngine === engine else { return nil }
        let pending = syncEngine.state.pendingRecordZoneChanges.filter(context.options.scope.contains)
        return await .init(pendingChanges: pending) { [store] id in
            if let record = await store.record(for: id.recordName) { return record }
            // 資料已經不在了，不用再送。
            syncEngine.state.remove(pendingRecordZoneChanges: [.saveRecord(id)])
            await store.dropMissing(id.recordName)
            return nil
        }
    }

    private func handle(_ sent: CKSyncEngine.Event.SentRecordZoneChanges) {
        store.didSave(sent.savedRecords)
        store.receiveDeletions(sent.deletedRecordIDs.map(\.recordName))
        for (id, error) in sent.failedRecordDeletes {
            if error.code == .unknownItem { store.receiveDeletions([id.recordName]) } else { report(error) }
        }
        for failure in sent.failedRecordSaves {
            let name = failure.record.recordID.recordName
            switch failure.error.code {
            case .serverRecordChanged:
                if let server = failure.error.serverRecord { store.receive([server]) }
            case .unknownItem:
                store.receiveDeletions([name]) // 另一人已經刪除。
            case .zoneNotFound where !isGuest:
                guard let zoneID = store.cloud?.zoneID else { return }
                store.changeCloudData { _, cloud in cloud.systemFields = [:] }
                engine?.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: zoneID))])
            case .zoneNotFound, .userDeletedZone:
                return zoneIsGone()
            default:
                report(failure.error)
                continue // 暫時性的錯誤由引擎重試，其他的等下次同步。
            }
            requeue(name)
        }
        // 上傳途中又改過的項目。
        sent.savedRecords.forEach { requeue($0.recordID.recordName) }
    }

    private func requeue(_ name: String) {
        guard let cloud = store.cloud, let change = cloud.dirty[name] else { return }
        let id = CKRecord.ID(recordName: name, zoneID: cloud.zoneID)
        engine?.state.add(pendingRecordZoneChanges: [change.deleted ? .deleteRecord(id) : .saveRecord(id)])
    }

    private func report(_ error: CKError) { problem = Self.describe(error) }

    private func zoneIsGone() {
        turnOff(because: isGuest ? "對方已停止共用，同步已停止。這台手機的資料還在。"
                                 : "iCloud 上的資料已被刪除，同步已停止。這台手機的資料還在。")
    }
}

/// SwiftUI 沒有接收 iCloud 邀請的方法，所以要經過 UIKit 的 delegate。
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        CloudSync.shared.resume()
        return true
    }

    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        configuration.delegateClass = SceneDelegate.self
        return configuration
    }
}

final class SceneDelegate: NSObject, UIWindowSceneDelegate {
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        if let metadata = options.cloudKitShareMetadata { Task { await CloudSync.shared.accept(metadata) } }
    }

    func windowScene(_ windowScene: UIWindowScene, userDidAcceptCloudKitShareWith metadata: CKShare.Metadata) {
        Task { await CloudSync.shared.accept(metadata) }
    }
}
