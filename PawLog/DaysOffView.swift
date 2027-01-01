import SwiftUI

/// What the day-off screen was opened for.
struct DaysOffEdit: Identifiable {
    var day: Date
    /// Whether to take dogs again instead.
    var isRemoving: Bool
    var id: Date { day }
}

/// Sets a range of days on which you take no dogs, or takes them back.
struct DaysOffView: View {
    private struct Row: Identifiable {
        var dog: Dog
        var days: Set<DayOff>
        var id: UUID { dog.id }
    }

    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    private let isRemoving: Bool
    @State private var first: Date
    @State private var last: Date
    @State private var restoring = true
    @State private var confirming = false
    /// The name of the calendar event the dates came from. Only shown here, because days off have no name.
    @State private var eventTitle = ""

    init(edit: DaysOffEdit) {
        isRemoving = edit.isRemoving
        _first = State(initialValue: edit.day)
        _last = State(initialValue: edit.day)
    }

    var body: some View {
        let range = StayCalendar.range(today: .now)
        let today = Calendar.current.startOfDay(for: .now)
        let chosen = DayOff.days(from: first, through: max(first, last))
        // Days already set were accepted before; only the others can bring new conflicts.
        let days = isRemoving ? chosen.intersection(store.daysOff) : chosen.subtracting(store.daysOff)
        let staying = isRemoving ? [] : rows { $0.isWeekly ? [] : $0.days(among: days) }
        let weekly = rows { isRemoving ? $0.canceledVisits(among: days) : $0.isWeekly ? $0.days(among: days) : [] }
        NavigationStack {
            Form {
                if !isRemoving {
                    Section {
                        NavigationLink {
                            CalendarImportView(hint: "選一個不接狗狗的行程") { stay in
                                guard let days = stay.days(within: today...range.upperBound) else { return }
                                first = days.lowerBound
                                last = days.upperBound
                                eventTitle = stay.title
                            }
                        } label: { Label("從行事曆加入", systemImage: "calendar") }
                    } footer: {
                        if !eventTitle.isEmpty { Text("已帶入「\(eventTitle)」的日期。") }
                    }
                }
                Section {
                    DatePicker("開始", selection: $first, in: today...range.upperBound, displayedComponents: .date)
                    DatePicker("結束", selection: $last, in: first...max(first, range.upperBound), displayedComponents: .date)
                } footer: {
                    if days.isEmpty { Text(isRemoving ? "這段日期沒有設定不接狗狗。" : "這段日期都已經設定不接狗狗了。") }
                }
                if !staying.isEmpty {
                    Section {
                        list(staying)
                    } header: { Text("這段日期已經有狗狗") } footer: { Text("設定後這些狗狗的日期不會改變。") }
                }
                if !weekly.isEmpty {
                    Section {
                        list(weekly)
                        if isRemoving { Toggle("恢復這些來訪", isOn: $restoring) }
                    } header: { Text("每週固定的狗狗") } footer: {
                        Text(isRemoving ? "這些來訪目前是取消的。關掉的話，之後可以到狗狗的「調整來訪日期」打開。" : "這些來訪會自動取消。")
                    }
                }
            }
            // The end date can't be before the start.
            .onChange(of: first) { if last < first { last = first } }
            .navigationTitle(isRemoving ? "恢復接狗狗" : "設定不接狗狗")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("儲存") {
                        if staying.isEmpty { save(days) } else { confirming = true }
                    }
                    .disabled(days.isEmpty)
                }
            }
            .alert("這段日期已經有狗狗", isPresented: $confirming) {
                Button("取消", role: .cancel) {}
                Button("仍要設定") { save(days) }
            } message: {
                Text(staying.map { "\($0.dog.name)：\(DayOff.list($0.days))" }.joined(separator: "\n") + "\n確定要設定成不接狗狗嗎？")
            }
        }
    }

    private func rows(_ days: (Dog) -> Set<DayOff>) -> [Row] {
        store.dogs.map { Row(dog: $0, days: days($0)) }.filter { !$0.days.isEmpty }
    }

    private func list(_ rows: [Row]) -> some View {
        ForEach(rows) { row in
            VStack(alignment: .leading, spacing: 3) {
                Text(row.dog.name)
                Text(DayOff.list(row.days)).font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    private func save(_ days: Set<DayOff>) {
        if isRemoving { store.removeDaysOff(days, restoringVisits: restoring) } else { store.addDaysOff(days) }
        dismiss()
    }
}
