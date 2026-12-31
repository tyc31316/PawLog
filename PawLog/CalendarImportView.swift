import SwiftUI

/// Lets you choose calendar events to add as dogs.
struct CalendarImportView: View {
    private enum Phase { case loading, denied, ready }

    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    /// Empty means all calendars.
    @AppStorage("importCalendarID") private var calendarID = ""
    @State private var phase = Phase.loading
    @State private var stays: [CalendarStay] = []
    /// Names of the selected events, by event ID.
    @State private var names: [String: String] = [:]
    @State private var reader = CalendarReader()

    var body: some View {
        NavigationStack {
            Group {
                switch phase {
                case .loading: ProgressView()
                case .denied:
                    ContentUnavailableView("無法讀取行事曆", systemImage: "calendar.badge.exclamationmark",
                                           description: Text("請到「設定」裡的「歐拉上班日誌」，把行事曆改成完整取用。"))
                case .ready: list
                }
            }
            .navigationTitle("從行事曆加入")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(names.isEmpty ? "加入" : "加入 \(names.count) 隻", action: add)
                        .disabled(names.isEmpty || names.values.contains { $0.trimmingCharacters(in: .whitespaces).isEmpty })
                }
            }
        }
        .task {
            guard await reader.requestAccess() else { phase = .denied; return }
            stays = reader.stays()
            // The calendar chosen last time may no longer have any events.
            if !stays.contains(where: { $0.calendarID == calendarID }) { calendarID = "" }
            phase = .ready
        }
    }

    private var list: some View {
        let imported = Set(store.dogs.compactMap(\.calendarEventID))
        let shown = stays.filter { calendarID.isEmpty || $0.calendarID == calendarID }
        let calendars = Dictionary(stays.map { ($0.calendarID, $0.calendarName) }, uniquingKeysWith: { first, _ in first })
            .sorted { $0.value < $1.value }
        return List {
            Section {
                Picker("行事曆", selection: $calendarID) {
                    Text("全部").tag("")
                    ForEach(calendars, id: \.key) { Text($0.value).tag($0.key) }
                }
                // Hidden events must not stay selected.
                .onChange(of: calendarID) { names = [:] }
            } footer: {
                Text("點選寄養的行程，再把名字改成狗狗的名字。只會讀取，不會修改行事曆。")
            }
            Section("接下來 \(CalendarReader.daysAhead) 天") {
                if shown.isEmpty { Text("沒有行程。").foregroundStyle(.secondary) }
                ForEach(shown) { row($0, imported: imported.contains($0.id)) }
            }
        }
    }

    private func row(_ stay: CalendarStay, imported: Bool) -> some View {
        let selected = names[stay.id] != nil
        return VStack(alignment: .leading, spacing: 8) {
            Button {
                names[stay.id] = selected ? nil : stay.title
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: imported || selected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(imported ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(stay.title.isEmpty ? "（沒有標題）" : stay.title)
                        Text(imported ? "已加入" : stay.dog(named: "").stayText).font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(imported)
            .accessibilityAddTraits(selected ? .isSelected : [])
            if selected {
                TextField("狗狗的名字", text: Binding(get: { names[stay.id] ?? "" }, set: { names[stay.id] = $0 }))
                    .textFieldStyle(.roundedBorder)
            }
        }
    }

    private func add() {
        for stay in stays {
            if let name = names[stay.id] { store.save(stay.dog(named: name)) }
        }
        dismiss()
    }
}
