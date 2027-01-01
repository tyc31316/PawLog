import SwiftUI

/// All guests that were ever set up, opened from the settings.
struct DogArchiveView: View {
    @EnvironmentObject private var store: Store
    @State private var search = ""

    var body: some View {
        let all = ArchivedDog.all(store.dogs)
        let shown = search.isEmpty ? all : all.filter { $0.name.localizedCaseInsensitiveContains(search) }
        List(shown) { entry in
            NavigationLink { ArchivedDogView(entryID: entry.id) } label: {
                ArchivedDogRow(entry: entry, note: all.contains(where: entry.hasSameName) ? "有同名的狗，點進去可以合併" : nil)
            }
        }
        .searchable(text: $search, prompt: "名字")
        .overlay {
            if all.isEmpty {
                ContentUnavailableView("還沒有狗狗", systemImage: "books.vertical", description: Text("新增過的客人狗狗都會留在這裡。"))
            } else if shown.isEmpty { ContentUnavailableView.search(text: search) }
        }
        .navigationTitle("狗狗檔案庫")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct ArchivedDogRow: View {
    let entry: ArchivedDog
    var note: String?

    var body: some View {
        HStack(spacing: 12) {
            DogAvatar(dog: entry.profile, size: 48)
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.name).font(.headline).foregroundStyle(Color.primary)
                Text(summary).font(.subheadline).foregroundStyle(Color.secondary)
                if let note { Text(note).font(.footnote).foregroundStyle(.orange) }
            }
        }
    }

    private var summary: String {
        if let last = entry.lastVisit {
            return last.state == .current ? "照顧中・來過 \(entry.visitCount) 次" : "來過 \(entry.visitCount) 次・上次 \(last.last.formatted(.dateTime.year().month().day()))"
        }
        return entry.nextVisit.map { "第一次來：\($0.first.formatted(.dateTime.year().month().day()))" } ?? "還沒來過"
    }
}

/// What is saved about one guest and when it came.
private struct ArchivedDogView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    let entryID: UUID
    @State private var editing = false
    /// The visit whose dates are being changed.
    @State private var changing: Visit?
    @State private var merging = false
    @State private var separating: Visit?

    var body: some View {
        let all = ArchivedDog.all(store.dogs)
        if let entry = all.first(where: { $0.id == entryID }) {
            let profile = entry.profile
            List {
                Section {
                    HStack(spacing: 16) {
                        DogAvatar(dog: profile, size: 72)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(profile.name).font(.title2.bold())
                            Text("每 \(profile.updateIntervalHours) 小時更新").foregroundStyle(.secondary)
                        }
                    }
                }
                Section("參考照片") {
                    if profile.referenceFiles.isEmpty { Text("還沒有參考照片").foregroundStyle(.orange) }
                    else {
                        ScrollView(.horizontal) {
                            HStack {
                                ForEach(profile.referenceFiles, id: \.self) { name in
                                    ReferenceImage(url: store.referenceURL(name))
                                        .frame(width: 84, height: 84)
                                        .clipShape(RoundedRectangle(cornerRadius: 10))
                                }
                            }
                        }
                    }
                }
                if !profile.careNotes.isEmpty { Section("照顧須知") { Text(profile.careNotes) } }
                visits(of: entry)
                if all.count > 1 {
                    Section {
                        Button("和另一隻合併", systemImage: "arrow.triangle.merge") { merging = true }
                    } footer: {
                        Text("同一隻狗以前被新增過好幾次的話，可以合併成一筆。")
                    }
                }
            }
            .navigationTitle(entry.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .primaryAction) { Button("編輯") { editing = true } } }
            .sheet(isPresented: $editing) { ProfileEditView(entry: entry) }
            .sheet(item: $changing) { visit in
                if let dog = store.dog(visit.dogID) { VisitDatesView(dog: dog, visit: visit) }
            }
            .sheet(isPresented: $merging) { MergeView(entry: entry, others: all.filter { $0.id != entry.id }) }
            .alert("分成另一隻狗？", isPresented: Binding(get: { separating != nil }, set: { if !$0 { separating = nil } }), presenting: separating) { visit in
                Button("分開") { store.separate(visit.dogID) }
                Button("取消", role: .cancel) {}
            } message: { _ in Text("和這次一起設定的來訪也會一起分出去。資料都會保留，之後可以再合併。") }
        } else {
            // The entry is gone after deleting the dog or merging it into another.
            Color.clear.onAppear { dismiss() }
        }
    }

    @ViewBuilder private func visits(of entry: ArchivedDog) -> some View {
        let byYear = Dictionary(grouping: entry.visits) { Calendar.current.component(.year, from: $0.first) }
        let years = byYear.keys.sorted(by: >)
        ForEach(years, id: \.self) { year in
            Section {
                ForEach(byYear[year] ?? []) { visit in
                    Button { changing = visit } label: { row(visit) }
                        .disabled(entry.dogs.first { $0.id == visit.dogID }?.canChangeDates(of: visit) != true)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            if entry.dogs.count > 1 { Button("分開") { separating = visit }.tint(.orange) }
                        }
                }
            } header: {
                Text("\(String(year)) 年來訪紀錄")
            } footer: {
                if year == years.last {
                    Text("點一下可以改那次的日期。" + (entry.dogs.contains(where: \.isWeekly) ? "每週固定會來的狗，今天和之後的日期請到牠的頁面按「編輯」調整。" : "") + (entry.dogs.count > 1 ? "如果有一次其實是別的狗，往左滑可以分開。" : ""))
                }
            }
        }
    }

    private func row(_ visit: Visit) -> some View {
        LabeledContent {
            switch visit.state {
            case .past: EmptyView()
            case .current: Text("照顧中").foregroundStyle(.green)
            case .upcoming: Text("即將到來").foregroundStyle(.orange)
            }
        } label: { Text(Self.dates(visit)).foregroundStyle(Color.primary) }
    }

    static func dates(_ visit: Visit) -> String {
        let style = Date.FormatStyle.dateTime.month().day()
        if visit.first == visit.last { return visit.first.formatted(style.weekday()) }
        return "\(visit.first.formatted(style)) – \(visit.last.formatted(style))"
    }
}

/// Edits what belongs to the dog itself rather than to one stay, and applies it to all its stays. Also the place to delete it.
private struct ProfileEditView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    private let entry: ArchivedDog
    @State private var dog: Dog
    @State private var added: [String] = []
    @State private var importing = false
    @State private var confirmingDelete = false

    init(entry: ArchivedDog) {
        self.entry = entry
        _original = State(initialValue: entry.profile)
        _dog = State(initialValue: entry.profile)
    }

    /// What the edit began with, so changes that arrive from the other phone meanwhile aren't undone.
    @State private var original: Dog

    var body: some View {
        NavigationStack {
            Form {
                Section("基本資料") {
                    TextField("名字", text: $dog.name)
                    Stepper("每 \(dog.updateIntervalHours) 小時更新", value: $dog.updateIntervalHours, in: 1...24)
                }
                ReferencePhotosSection(files: $dog.referenceFiles, added: $added, importing: $importing)
                Section("照顧須知") {
                    TextField("餵食、用藥、習慣", text: $dog.careNotes, axis: .vertical).lineLimit(3...8)
                }
                Section { Button("刪除這隻狗和所有紀錄", role: .destructive) { confirmingDelete = true } }
            }
            .navigationTitle("編輯")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { close() }.disabled(importing)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("儲存") {
                        store.saveProfile(dog, editedFrom: original, of: entry.id)
                        close()
                    }
                    .disabled(importing || dog.name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .interactiveDismissDisabled()
            .alert("刪除\(entry.name)？", isPresented: $confirmingDelete) {
                Button("刪除", role: .destructive) {
                    store.deleteEntry(entry.id)
                    close()
                }
                Button("取消", role: .cancel) {}
            } message: { Text("所有來訪紀錄、照片和照顧紀錄都會刪除，包括照顧中和即將到來的。刪除後無法復原。") }
        }
    }

    /// The stays have copies of the added photos by now, or don't need them.
    private func close() {
        added.forEach(store.removeReference)
        dismiss()
    }
}

/// Changes the dates of one visit and nothing else.
private struct VisitDatesView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    let dog: Dog
    let visit: Visit
    @State private var first: Date
    @State private var last: Date
    /// Days you take no dogs that the visit would cover; not empty while asking whether to save anyway.
    @State private var conflicts: Set<DayOff> = []

    init(dog: Dog, visit: Visit) {
        self.dog = dog
        self.visit = visit
        _first = State(initialValue: visit.first)
        _last = State(initialValue: visit.last)
    }

    /// These are records of the past. Only a stay itself can be moved to coming days.
    private var isRecord: Bool { dog.isWeekly || visit.kept != nil }

    var body: some View {
        NavigationStack {
            Form {
                DatePicker("開始", selection: $first, in: ...(isRecord ? .now : .distantFuture), displayedComponents: .date)
                DatePicker("結束", selection: $last, in: first...max(first, isRecord ? .now : .distantFuture), displayedComponents: .date)
            }
            .onChange(of: first) { last = max(first, last) }
            .navigationTitle("來訪日期")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("儲存") {
                        if !isRecord {
                            var changed = dog
                            changed.changeDates(of: visit, from: first, through: last)
                            conflicts = changed.newConflicts(with: store.daysOff, replacing: dog)
                        }
                        if conflicts.isEmpty { save() }
                    }
                }
            }
            .alert("這幾天不接狗狗", isPresented: Binding(get: { !conflicts.isEmpty }, set: { if !$0 { conflicts = [] } })) {
                Button("取消", role: .cancel) {}
                Button("仍要儲存") { save() }
            } message: { Text("\(dog.name)的日期和不接狗狗的日子重疊：\(DayOff.list(conflicts))。確定要儲存嗎？") }
        }
        .presentationDetents([.medium])
    }

    private func save() {
        store.changeDates(of: visit, from: first, through: last)
        dismiss()
    }
}

/// Chooses the entry that is really the same dog. Entries are never merged by themselves, because different dogs can share a name.
private struct MergeView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    let entry: ArchivedDog
    let others: [ArchivedDog]
    @State private var chosen: ArchivedDog?

    var body: some View {
        let same = others.filter(entry.hasSameName), rest = others.filter { !entry.hasSameName(as: $0) }
        NavigationStack {
            List {
                if !same.isEmpty { Section("名字相同") { ForEach(same, content: row) } }
                if !rest.isEmpty { Section(same.isEmpty ? "" : "其他狗狗") { ForEach(rest, content: row) } }
            }
            .navigationTitle("哪一隻也是\(entry.name)？")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
            .alert("合併成同一隻狗？", isPresented: Binding(get: { chosen != nil }, set: { if !$0 { chosen = nil } }), presenting: chosen) { other in
                Button("合併") {
                    store.merge(other.id, into: entry.id)
                    dismiss()
                }
                Button("取消", role: .cancel) {}
            } message: { Text("「\($0.name)」和「\(entry.name)」的來訪紀錄會放在一起，名字、照片和更新頻率用最近一次的。之後可以再分開。") }
        }
    }

    private func row(_ other: ArchivedDog) -> some View {
        Button { chosen = other } label: { ArchivedDogRow(entry: other) }
    }
}

/// The guests in the archive, to fill in a new dog with one tap.
struct ArchivePicker: View {
    let entries: [ArchivedDog]
    let selected: UUID?
    let action: (ArchivedDog) -> Void

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 12) {
                ForEach(entries) { entry in
                    let isSelected = entry.id == selected
                    Button { action(entry) } label: {
                        VStack(spacing: 6) {
                            DogAvatar(dog: entry.profile, size: 60)
                                .overlay { if isSelected { Circle().strokeBorder(.tint, lineWidth: 3) } }
                            Text(entry.name).font(.caption).lineLimit(1)
                                .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                        }
                        .frame(width: 72)
                        .contentShape(Rectangle())
                    }
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
        }
        .scrollIndicators(.hidden)
        .frame(minHeight: 88)
        // Without this, a tap anywhere in the row would press every button in it.
        .buttonStyle(.plain)
    }
}
