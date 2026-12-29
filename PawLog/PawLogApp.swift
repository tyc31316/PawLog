import SwiftUI

@main
struct PawLogApp: App {
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate
    @StateObject private var sync = CloudSync.shared
    @StateObject private var store = CloudSync.shared.store
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            DogListView()
                .environmentObject(store)
                .environmentObject(sync)
                .task(id: store.dogs) {
                    await Reminders.reschedule(store.dogs)
                }
                .onChange(of: scenePhase, initial: true) {
                    // 平常由 iCloud 推播通知變更；打開 app 時再確認一次。
                    if scenePhase == .active { Task { await sync.syncNow() } }
                }
                .alert("發生問題", isPresented: Binding(get: { store.errorMessage != nil },
                                                    set: { if !$0 { store.errorMessage = nil } })) {
                    Button("好") {}
                } message: { Text(store.errorMessage ?? "") }
        }
    }
}
