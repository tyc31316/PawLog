import SwiftUI

@main
struct PawLogApp: App {
    @StateObject private var sync = CloudSync.shared
    @StateObject private var store = CloudSync.shared.store
    @Environment(\.scenePhase) private var scenePhase
    @State private var tab = AppTab.dogs
    @State private var dogsPath = NavigationPath()
    @State private var calendarPath = NavigationPath()

    private enum AppTab { case dogs, calendar, settings }

    var body: some Scene {
        WindowGroup {
            TabView(selection: $tab) {
                Tab("狗狗", systemImage: "pawprint.fill", value: .dogs) { DogListView(path: $dogsPath) }
                Tab("行事曆", systemImage: "calendar", value: .calendar) { StayCalendarView(path: $calendarPath) }
                Tab("設定", systemImage: "gearshape", value: .settings) { SettingsView() }
                    // Sync is only found in the settings, so point there if it stops working.
                    .badge(sync.problem == nil ? nil : Text("!"))
            }
                .environmentObject(store)
                .environmentObject(sync)
                .environment(\.showDogList, ShowDogListAction {
                    dogsPath = NavigationPath()
                    calendarPath = NavigationPath()
                    tab = .dogs
                })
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

/// Goes to the list of dogs from any tab, closing the dog pages that are open.
struct ShowDogListAction {
    var action: () -> Void = {}
    func callAsFunction() { action() }
}

extension EnvironmentValues {
    @Entry var showDogList = ShowDogListAction()
}
