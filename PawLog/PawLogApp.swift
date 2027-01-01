import SwiftUI

@main
struct PawLogApp: App {
    @StateObject private var sync = CloudSync.shared
    @StateObject private var store = CloudSync.shared.store
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            TabView {
                Tab("狗狗", systemImage: "pawprint.fill") { DogListView() }
                Tab("行事曆", systemImage: "calendar") { StayCalendarView() }
                Tab("設定", systemImage: "gearshape") { SettingsView() }
            }
                .environmentObject(store)
                .environmentObject(sync)
                .task(id: store.dogs) {
                    await Reminders.reschedule(store.dogs)
                }
                .onChange(of: scenePhase, initial: true) {
                    if scenePhase == .active { sync.resume() } else if scenePhase == .background { sync.pause() }
                }
                .alert("發生問題", isPresented: Binding(get: { store.errorMessage != nil },
                                                    set: { if !$0 { store.errorMessage = nil } })) {
                    Button("好") {}
                } message: { Text(store.errorMessage ?? "") }
        }
    }
}
