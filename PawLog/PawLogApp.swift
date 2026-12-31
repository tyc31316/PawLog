import SwiftUI

@main
struct PawLogApp: App {
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate
    @StateObject private var sync = CloudSync.shared
    @StateObject private var store = CloudSync.shared.store
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            TabView {
                Tab("狗狗", systemImage: "pawprint.fill") { DogListView() }
                Tab("行事曆", systemImage: "calendar") { StayCalendarView() }
            }
                .environmentObject(store)
                .environmentObject(sync)
                .task(id: store.dogs) {
                    await Reminders.reschedule(store.dogs)
                }
                .onChange(of: scenePhase, initial: true) {
                    // iCloud push normally announces changes; check once more when the app opens.
                    if scenePhase == .active { Task { await sync.syncNow() } }
                }
                .alert("發生問題", isPresented: Binding(get: { store.errorMessage != nil },
                                                    set: { if !$0 { store.errorMessage = nil } })) {
                    Button("好") {}
                } message: { Text(store.errorMessage ?? "") }
        }
    }
}
