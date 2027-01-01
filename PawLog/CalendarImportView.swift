import SwiftUI

/// Lets you choose one calendar event, whose name and dates fill in the screen before this one. Nothing is saved here.
struct CalendarImportView: View {
    private enum Phase { case loading, denied, ready }

    /// What the event is for, such as "選一個寄養的行程".
    let hint: String
    /// Events that can't be chosen again, because they were already added.
    var imported: Set<String> = []
    let onPick: (CalendarStay) -> Void
    @Environment(\.dismiss) private var dismiss
    /// Empty means all calendars.
    @AppStorage("importCalendarID") private var calendarID = ""
    @State private var phase = Phase.loading
    @State private var stays: [CalendarStay] = []
    @State private var reader = CalendarReader()

    var body: some View {
        Group {
            switch phase {
            case .loading: ProgressView()
            case .denied:
                ContentUnavailableView("無法讀取行事曆", systemImage: "calendar.badge.exclamationmark",
                                       description: Text("請到「設定」裡的「歐拉要上班」，把行事曆改成完整取用。"))
            case .ready: list
            }
        }
        .navigationTitle("從行事曆加入")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard await reader.requestAccess() else { phase = .denied; return }
            stays = reader.stays()
            // The calendar chosen last time may no longer have any events.
            if !stays.contains(where: { $0.calendarID == calendarID }) { calendarID = "" }
            phase = .ready
        }
    }

    private var list: some View {
        let shown = stays.filter { calendarID.isEmpty || $0.calendarID == calendarID }
        let calendars = Dictionary(stays.map { ($0.calendarID, $0.calendarName) }, uniquingKeysWith: { first, _ in first })
            .sorted { $0.value < $1.value }
        return List {
            Section {
                Picker("行事曆", selection: $calendarID) {
                    Text("全部").tag("")
                    ForEach(calendars, id: \.key) { Text($0.value).tag($0.key) }
                }
            } footer: {
                Text("\(hint)，名稱和日期會帶回上一頁，按「儲存」才會加入。只會讀取，不會修改行事曆。")
            }
            Section("接下來 \(CalendarReader.daysAhead) 天") {
                if shown.isEmpty { Text("沒有行程。").foregroundStyle(.secondary) }
                ForEach(shown) { row($0) }
            }
        }
    }

    private func row(_ stay: CalendarStay) -> some View {
        let isImported = imported.contains(stay.id)
        return Button {
            onPick(stay)
            dismiss()
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(stay.title.isEmpty ? "（沒有標題）" : stay.title)
                    .foregroundStyle(isImported ? .secondary : .primary)
                Text(stay.filling(Dog()).stayText + (isImported ? "・已加入" : ""))
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isImported)
    }
}
