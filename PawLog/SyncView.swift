import CloudKit
import SwiftUI

struct SyncView: View {
    @EnvironmentObject private var sync: CloudSync
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var sharing: SharingItem?

    var body: some View {
        NavigationStack {
            Form {
                if let problem = sync.problem {
                    Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
                if sync.isOn { connected } else { off }
            }
            .navigationTitle("iCloud 同步")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .sheet(item: $sharing) { item in
                ShareSheet(share: item.share, sync: sync).ignoresSafeArea()
            }
        }
    }

    private var off: some View {
        Section {
            Button(sync.isBusy ? "正在連線…" : "開啟 iCloud 同步") { Task { await sync.turnOn() } }
                .disabled(sync.isBusy)
        } footer: {
            Text("狗狗資料、參考照片和照顧紀錄會存到你的 iCloud；相簿裡的照片不會上傳。\n\n只要一個人開啟並送出邀請。另一人不用按這裡，直接點邀請連結即可。")
        }
    }

    @ViewBuilder private var connected: some View {
        Section {
            if let last = sync.lastSync {
                LabeledContent("上次同步", value: last.formatted(date: .omitted, time: .standard))
            }
            if let waiting = store.cloud?.dirty.count, waiting > 0 { LabeledContent("等待上傳", value: "\(waiting) 筆") }
            Button(sync.isBusy ? "同步中…" : "立即同步") { Task { await sync.syncNow() } }.disabled(sync.isBusy)
        } footer: { Text("沒有網路時照常使用，連上後會自動補傳。") }
        Section {
            Button(sync.isGuest ? "查看共用設定" : "邀請另一半") {
                Task { if let share = await sync.share() { sharing = SharingItem(share: share) } }
            }
            .disabled(sync.isBusy)
        } footer: {
            Text(sync.isGuest ? "你正在使用對方分享的資料。" : "對方可以查看、新增、修改和刪除所有狗狗的資料。")
        }
        Section {
            Button("在這台手機停止同步", role: .destructive) { sync.turnOff() }
        } footer: { Text("這台手機和 iCloud 上的資料都會保留。") }
    }
}

private struct SharingItem: Identifiable {
    let share: CKShare
    var id: CKRecord.ID { share.recordID }
}

/// The system's iCloud invitation screen.
private struct ShareSheet: UIViewControllerRepresentable {
    let share: CKShare
    let sync: CloudSync

    func makeCoordinator() -> Coordinator { Coordinator(sync: sync) }

    func makeUIViewController(context: Context) -> UICloudSharingController {
        let controller = UICloudSharingController(share: share, container: sync.container)
        controller.availablePermissions = [.allowPrivate, .allowReadWrite]
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: UICloudSharingController, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, UICloudSharingControllerDelegate {
        let sync: CloudSync
        init(sync: CloudSync) { self.sync = sync }

        func itemTitle(for controller: UICloudSharingController) -> String? { "歐拉上班日誌" }
        func cloudSharingController(_ controller: UICloudSharingController, failedToSaveShareWithError error: Error) {}
        func cloudSharingControllerDidStopSharing(_ controller: UICloudSharingController) {
            // After the owner stops sharing, their own data keeps syncing as usual.
            if sync.isGuest { sync.turnOff(because: "已離開共用，同步已停止。這台手機的資料還在。") }
        }
    }
}
