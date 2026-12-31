import AuthenticationServices
import SwiftUI

struct SyncView: View {
    @EnvironmentObject private var sync: CloudSync
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.webAuthenticationSession) private var browser
    @State private var confirmingStop = false

    var body: some View {
        NavigationStack {
            Form {
                if let problem = sync.problem {
                    Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
                if !sync.isOn || sync.needsSignIn { signIn }
                if sync.isOn { connected }
            }
            .navigationTitle("同步")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
    }

    private var signIn: some View {
        Section {
            Button(sync.isBusy ? "正在登入…" : "用 Google 帳號登入") {
                Task {
                    await sync.signIn { url, scheme in try await browser.authenticate(using: url, callbackURLScheme: scheme) }
                }
            }
            .disabled(sync.isBusy)
        } footer: {
            Text("兩個人各用自己的 Google 帳號登入，只有安全規則裡的帳號能使用。\n\n狗狗資料、參考照片和照顧紀錄會存到 Firebase，兩支手機共用同一份；相簿裡的照片不會上傳。兩邊原有的狗狗會合在一起，如果都加過同一隻，請刪掉其中一隻。")
        }
    }

    @ViewBuilder private var connected: some View {
        Section {
            if let email = sync.email { LabeledContent("帳號", value: email) }
            if let last = sync.lastSync {
                LabeledContent("上次同步", value: last.formatted(date: .omitted, time: .standard))
            }
            if let waiting = store.cloud?.dirty.count, waiting > 0 { LabeledContent("等待上傳", value: "\(waiting) 筆") }
            if !sync.needsSignIn {
                Button(sync.isBusy ? "同步中…" : "立即同步") { Task { await sync.syncNow() } }.disabled(sync.isBusy)
            }
        } footer: { Text("App 開著時會自動同步。沒有網路時照常使用，連上後會自動補傳。") }
        Section {
            Button("在這台手機停止同步", role: .destructive) { confirmingStop = true }
                .confirmationDialog("停止同步並登出？", isPresented: $confirmingStop, titleVisibility: .visible) {
                    Button("停止同步", role: .destructive) { Task { await sync.turnOff() } }
                } message: {
                    if let waiting = store.cloud?.dirty.count, waiting > 0 { Text("還有 \(waiting) 筆沒上傳，另一支手機會看不到。") }
                }
        } footer: { Text("這台手機和 Firebase 上的資料都會保留。") }
    }
}
