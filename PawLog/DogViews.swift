import PhotosUI
import SwiftUI

struct DogListView: View {
    @EnvironmentObject private var store: Store
    @State private var adding = false
    @State private var addingDaysOff = false
    @State private var syncing = false
    @State private var cleaning = false
    @State private var askingIfSent = false
    @EnvironmentObject private var sync: CloudSync

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 60)) { context in
                // context.date can be up to a minute old, so a stay ended just now would still look active.
                let now = max(context.date, .now)
                let staying = store.dogs.filter { $0.isStaying(at: now) }
                    .sorted { $0.nextUpdateDue < $1.nextUpdateDue }
                let upcoming = store.dogs.filter { $0.isListedAsUpcoming(at: now) }
                    .sorted { $0.nextArrival(after: now) < $1.nextArrival(after: now) }
                let mine = store.dogs.filter(\.isMine)
                let endedCount = store.dogs.count { $0.hasEnded(at: now) }
                List {
                    if !staying.isEmpty {
                        Section("照顧中") {
                            ForEach(staying) { dog in
                                let canUndo = store.canUndoMark(dog.id, now: now)
                                DogRow(dog: dog, now: context.date)
                                    // A full swipe marks the update but never undoes it, so swiping twice does no harm.
                                    .swipeActions(edge: .leading, allowsFullSwipe: !canUndo) {
                                        if canUndo {
                                            Button("復原標記", systemImage: "arrow.uturn.backward") { store.undoMark(dog.id) }.tint(.orange)
                                        } else {
                                            Button("標記已更新", systemImage: "checkmark") { store.markUpdated(dog.id) }.tint(.green)
                                        }
                                    }
                                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                        Button("結束", systemImage: "house") { withAnimation { store.endStay(dog.id) } }.tint(.red)
                                    }
                            }
                        }
                    }
                    if !upcoming.isEmpty {
                        Section("即將到來") {
                            ForEach(upcoming) { dog in
                                DogRow(dog: dog, upcomingAt: now)
                                    // A weekly dog sent home today moves here, because it comes again.
                                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                        if dog.canResume(at: now) {
                                            Button("恢復照顧", systemImage: "arrow.uturn.backward") { withAnimation { store.resumeStay(dog.id) } }.tint(.orange)
                                        }
                                    }
                            }
                        }
                    }
                    if !mine.isEmpty {
                        Section("我的狗") { ForEach(mine) { DogRow(dog: $0) } }
                    }
                    if endedCount > 0 {
                        Section {
                            NavigationLink(value: EndedDogsRoute()) {
                                Label("已結束的狗狗", systemImage: "archivebox").badge(endedCount)
                            }
                        }
                    }
                }
                .overlay {
                    if store.dogs.isEmpty {
                        ContentUnavailableView("還沒有狗狗", systemImage: "pawprint.fill",
                                               description: Text("按右上角的＋新增，再放 3 到 5 張參考照片。"))
                    }
                }
            }
            .navigationTitle("歐拉要上班")
            .navigationDestination(for: UUID.self) { DogDetailView(dogID: $0) }
            .navigationDestination(for: EndedDogsRoute.self) { _ in EndedDogsView() }
            .refreshable { await sync.syncNow() }
            .toolbar {
                if sync.isAvailable {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("同步", systemImage: sync.problem == nil ? "arrow.triangle.2.circlepath.icloud" : "exclamationmark.icloud") { syncing = true }
                    }
                }
                if !store.dogs.isEmpty {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("整理照片", systemImage: "photo.stack") { cleaning = true }
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("加不接狗狗的日期", systemImage: "calendar.badge.minus") { addingDaysOff = true }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("新增狗狗", systemImage: "plus") { adding = true }
                }
            }
            .sheet(isPresented: $adding) { DogEditView(dog: Dog()) }
            .sheet(isPresented: $addingDaysOff) {
                DaysOffView(edit: DaysOffEdit(day: Calendar.current.startOfDay(for: .now), isRemoving: false))
            }
            .sheet(isPresented: $cleaning) { CleanupView() }
            .sheet(isPresented: $syncing) { SyncView() }
        }
        // The update screen asks when you come back from Rover. An update still pending at launch means iOS closed the app meanwhile.
        .onAppear { askingIfSent = store.pending != nil }
        .sentAlert(isPresented: $askingIfSent, dogName: store.pending.flatMap { store.dog($0.dogID)?.name } ?? "") {
            store.confirmPending()
        } notYet: { store.discardPending() }
    }
}

private struct EndedDogsRoute: Hashable {}

/// All dogs whose stay is over, opened from the button at the bottom of the home screen.
private struct EndedDogsView: View {
    @EnvironmentObject private var store: Store

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let now = max(context.date, .now)
            let ended = store.dogs.filter { $0.hasEnded(at: now) }
            List(ended) { dog in
                DogRow(dog: dog)
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        if dog.canResume(at: now) {
                            Button("恢復照顧", systemImage: "arrow.uturn.backward") { withAnimation { store.resumeStay(dog.id) } }.tint(.orange)
                        }
                    }
            }
            .overlay {
                if ended.isEmpty { ContentUnavailableView("沒有已結束的狗狗", systemImage: "archivebox") }
            }
        }
        .navigationTitle("已結束的狗狗")
    }
}

private struct DogRow: View {
    let dog: Dog
    /// Shows how long ago the last update was; nil for dogs that are not staying.
    var now: Date?
    /// Shows when the dog comes, as seen from that time; nil for dogs that are not upcoming.
    var upcomingAt: Date?

    var body: some View {
        NavigationLink(value: dog.id) {
            HStack(spacing: 12) {
                DogAvatar(dog: dog, size: 48)
                VStack(alignment: .leading, spacing: 3) {
                    Text(dog.name).font(.headline)
                    if let now { UpdateStatus(dog: dog, now: now) }
                    else if let upcomingAt {
                        Text(unbroken(dog.upcomingText(at: upcomingAt))).font(.subheadline).foregroundStyle(.secondary)
                    }
                    else if !dog.breed.isEmpty { Text(dog.breed).font(.subheadline).foregroundStyle(.secondary) }
                    if upcomingAt != nil || dog.isMine, dog.referenceFiles.isEmpty {
                        Text("還沒有參考照片").font(.footnote).foregroundStyle(.orange)
                    }
                }
            }
        }
    }

    /// Word joiners keep each date on one line, so a long list only wraps between dates.
    private func unbroken(_ dates: String) -> String {
        dates.split(separator: "、").map { $0.map(String.init).joined(separator: "\u{2060}") }.joined(separator: "、")
    }
}

struct UpdateStatus: View {
    let dog: Dog
    let now: Date

    var body: some View {
        let overdue = dog.nextUpdateDue <= now
        HStack(spacing: 6) {
            Image(systemName: overdue ? "exclamationmark.circle.fill" : "clock").accessibilityHidden(true)
            if let last = dog.lastUpdate, now.timeIntervalSince(last) < 60 {
                Text("上次更新：剛剛")
            } else if let last = dog.lastUpdate {
                Text("上次更新：\(last, format: .relative(presentation: .numeric))")
            } else {
                Text("還沒更新過")
            }
        }
            .font(.subheadline)
            .foregroundStyle(overdue ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
    }
}

/// When this phone last sent an update, which is where picking photos starts.
struct OwnUpdateStatus: View {
    let dog: Dog
    let now: Date

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "photo").accessibilityHidden(true)
            if let last = dog.ownUpdate, now.timeIntervalSince(last) < 60 {
                Text("自己上次更新：剛剛")
            } else if let last = dog.ownUpdate {
                Text("自己上次更新：\(last, format: .relative(presentation: .numeric))")
            } else {
                Text("自己還沒更新過")
            }
        }
        .font(.subheadline).foregroundStyle(.secondary)
    }
}

struct DogAvatar: View {
    @EnvironmentObject private var store: Store
    let dog: Dog
    let size: CGFloat

    var body: some View {
        Group {
            if let name = dog.referenceFiles.first { ReferenceImage(url: store.referenceURL(name)) }
            else { Image(systemName: "pawprint.fill").foregroundStyle(.secondary) }
        }
        .frame(width: size, height: size)
        .background(.quaternary)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }
}

struct ReferenceImage: View {
    @EnvironmentObject private var store: Store
    let url: URL
    @State private var image: CGImage?

    var body: some View {
        Color.clear
            .overlay {
                if let image { Image(decorative: image, scale: 1).resizable().scaledToFill() }
            }
            .clipped()
            .task(id: "\(url.path)#\(store.photoVersion)") { image = (try? Data(contentsOf: url)).flatMap { ImageTools.decode($0, maxSide: 300) } }
    }
}

struct DogDetailView: View {
    @EnvironmentObject private var store: Store
    let dogID: UUID
    @State private var editing = false
    @State private var reviewing = false
    @State private var writingNote = false
    @State private var note = ""

    var body: some View {
        if let dog = store.dog(dogID) {
            List {
                if dog.isMine {
                    Section {
                        Text(dog.referenceFiles.isEmpty ? "按「編輯」加入參考照片，才能認出牠。" : "有 \(dog.referenceFiles.count) 張參考照片可以認出牠。")
                    } footer: { Text("自己的狗不用更新。整理照片時，有牠的照片會留著。") }
                } else {
                    Section {
                        TimelineView(.periodic(from: .now, by: 60)) { UpdateStatus(dog: dog, now: $0.date) }
                        if store.cloud != nil || dog.ownUpdate != dog.lastUpdate {
                            TimelineView(.periodic(from: .now, by: 60)) { OwnUpdateStatus(dog: dog, now: $0.date) }
                        }
                        Button { reviewing = true } label: {
                            HStack {
                                Image(systemName: "photo.on.rectangle.angled").accessibilityHidden(true)
                                Text("準備更新")
                            }
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        TimelineView(.periodic(from: .now, by: 60)) { context in
                            // For a few minutes after marking, the same button takes it back.
                            let canUndo = store.canUndoMark(dogID, now: max(context.date, .now))
                            Button { canUndo ? store.undoMark(dogID) : store.markUpdated(dogID) } label: {
                                HStack {
                                    Image(systemName: canUndo ? "arrow.uturn.backward" : "checkmark").accessibilityHidden(true)
                                    Text(canUndo ? "復原標記" : "標記已更新")
                                }
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }
                Section("快速紀錄") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 12) {
                        ForEach(CareKind.allCases) { kind in
                            Button {
                                if kind == .note { writingNote = true }
                                else { store.add(CareEvent(dogID: dogID, kind: kind)) }
                            } label: {
                                VStack(spacing: 6) {
                                    Image(systemName: kind.symbol).font(.title3).frame(height: 24)
                                    Text(kind.title).font(.caption)
                                }
                                .frame(maxWidth: .infinity, minHeight: 60)
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }
                if !dog.careNotes.isEmpty { Section("照顧須知") { Text(dog.careNotes) } }
                let events = store.events(for: dogID)
                if !events.isEmpty {
                    Section("紀錄") {
                        ForEach(events) { event in
                            VStack(alignment: .leading) {
                                HStack {
                                    Label(event.kind.title, systemImage: event.kind.symbol)
                                    Spacer()
                                    Text(event.date, format: .dateTime.month().day().hour().minute())
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                if !event.note.isEmpty { Text(event.note).font(.subheadline) }
                            }
                            .swipeActions { Button("刪除", role: .destructive) { store.delete(event) } }
                        }
                    }
                }
            }
            .navigationTitle(dog.name)
            .toolbar { ToolbarItem(placement: .primaryAction) { Button("編輯") { editing = true } } }
            .sheet(isPresented: $editing) { DogEditView(dog: dog) }
            .sheet(isPresented: $reviewing) { ReviewView(dog: dog) }
            .alert("新增備註", isPresented: $writingNote) {
                TextField(dog.isMine ? "想記下的事" : "會原文放進更新草稿", text: $note)
                Button("取消", role: .cancel) { note = "" }
                Button("儲存") {
                    if !note.isEmpty { store.add(CareEvent(dogID: dogID, kind: .note, note: note)) }
                    note = ""
                }
            }
        } else {
            ContentUnavailableView("找不到這隻狗", systemImage: "pawprint")
        }
    }
}

struct DogEditView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var dog: Dog
    @State private var picked: [PhotosPickerItem] = []
    @State private var added: [String] = []
    @State private var importing = false
    @State private var problem: String?
    @State private var confirmingDelete = false
    /// Days you take no dogs that the stay would cover; not empty while asking whether to save anyway.
    @State private var conflicts: Set<DayOff> = []

    init(dog: Dog) { _dog = State(initialValue: dog) }

    var body: some View {
        NavigationStack {
            Form {
                if store.dog(dog.id) == nil {
                    Section {
                        NavigationLink {
                            CalendarImportView(hint: "選一個寄養的行程", imported: Set(store.dogs.compactMap(\.calendarEventID))) { dog = $0.filling(dog) }
                        } label: { Label("從行事曆加入", systemImage: "calendar") }
                    }
                }
                Section {
                    TextField("名字", text: $dog.name)
                    Toggle("這是我自己的狗", isOn: $dog.isMine.animation())
                    if !dog.isMine {
                        Toggle("每週固定會來", isOn: weekly.animation())
                        if dog.isWeekly {
                            weekdayPicker
                            DatePicker("從哪天開始", selection: $dog.stayStart, displayedComponents: .date)
                            Toggle("設定最後一天", isOn: hasWeeklyEnd.animation())
                            if dog.weeklyEnd != nil {
                                DatePicker("最後一天", selection: Binding(get: { dog.weeklyEnd ?? dog.stayStart }, set: { dog.weeklyEnd = $0 }),
                                           in: dog.stayStart..., displayedComponents: .date)
                            }
                            NavigationLink { WeeklyDaysView(dog: $dog) } label: {
                                let skipped = dog.usualVisits(from: .now, months: WeeklyDaysView.maxMonths).count { dog.isSkipped($0) || store.daysOff.contains(DayOff($0)) }
                                // An empty value would leave VoiceOver without a name for the row.
                                if skipped > 0 { LabeledContent("調整來訪日期", value: "已取消 \(skipped) 天") }
                                else { Text("調整來訪日期") }
                            }
                            .disabled(dog.weekdays?.isEmpty == true)
                        } else {
                            DatePicker("開始", selection: $dog.stayStart, displayedComponents: .date)
                            DatePicker("結束", selection: $dog.stayEnd, in: dog.stayStart..., displayedComponents: .date)
                        }
                        Stepper("每 \(dog.updateIntervalHours) 小時更新", value: $dog.updateIntervalHours, in: 1...24)
                    }
                } header: { Text("基本資料") } footer: {
                    if dog.isMine { Text("沒有寄養日期，也不會提醒更新。照片隨時都會認牠，整理照片時不會放進待刪除。") }
                    else if dog.isWeekly { Text("當天來、當天走，會標在行事曆上未來一年的這幾天。某一天不來，就到「調整來訪日期」關掉；以後都不來了，就設定最後一天。不接狗狗的日子會自動取消。") }
                }
                Section {
                    if !dog.referenceFiles.isEmpty {
                        ScrollView(.horizontal) {
                            HStack {
                                ForEach(dog.referenceFiles, id: \.self) { name in
                                    ReferenceImage(url: store.referenceURL(name))
                                        .frame(width: 84, height: 84)
                                        .clipShape(RoundedRectangle(cornerRadius: 10))
                                        .overlay(alignment: .topTrailing) {
                                            Button("移除參考照片", systemImage: "xmark.circle.fill") {
                                                dog.referenceFiles.removeAll { $0 == name }
                                            }
                                            .labelStyle(.iconOnly).buttonStyle(.plain).padding(4)
                                        }
                                }
                            }
                        }
                    }
                    PhotosPicker("加入參考照片", selection: $picked, maxSelectionCount: 8, matching: .images)
                        .disabled(importing)
                    if let problem { Text(problem).foregroundStyle(.red) }
                } header: { Text("參考照片") } footer: {
                    Text("建議 3 到 5 張、只有這隻狗、包含正面和側面。")
                }
                Section("照顧須知") {
                    TextField("餵食、用藥、習慣", text: $dog.careNotes, axis: .vertical).lineLimit(3...8)
                }
                if store.dog(dog.id) != nil {
                    Button("刪除這隻狗和所有紀錄", role: .destructive) { confirmingDelete = true }
                }
            }
            .navigationTitle(store.dog(dog.id) == nil ? "新增狗狗" : "編輯")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { added.forEach(store.removeReference); dismiss() }.disabled(importing)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("儲存") {
                        dog.stayEnd = max(dog.stayStart, dog.stayEnd)
                        dog.weeklyEnd = dog.weeklyEnd.map { max(dog.stayStart, $0) }
                        conflicts = dog.newConflicts(with: store.daysOff, replacing: store.dog(dog.id))
                        if conflicts.isEmpty { save() }
                    }
                    .disabled(importing || dog.name.trimmingCharacters(in: .whitespaces).isEmpty || (dog.isWeekly && dog.weekdays?.isEmpty == true))
                }
            }
            .interactiveDismissDisabled()
            .onChange(of: picked) { _, items in
                if !items.isEmpty { Task { await importReferences(items) } }
            }
            .alert("這幾天不接狗狗", isPresented: Binding(get: { !conflicts.isEmpty }, set: { if !$0 { conflicts = [] } })) {
                Button("取消", role: .cancel) {}
                Button("仍要儲存") { save() }
            } message: { Text("\(dog.name)的日期和不接狗狗的日子重疊：\(DayOff.list(conflicts))。確定要儲存嗎？") }
            .confirmationDialog("刪除後無法復原", isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button("刪除", role: .destructive) {
                    added.forEach(store.removeReference)
                    store.delete(dog)
                    dismiss()
                }
            }
        }
    }

    private func save() {
        added.filter { !dog.referenceFiles.contains($0) }.forEach(store.removeReference)
        store.save(dog)
        dismiss()
    }

    private var weekly: Binding<Bool> {
        Binding {
            dog.weekdays != nil
        } set: { on in
            dog.weekdays = on ? [Calendar.current.component(.weekday, from: dog.stayStart)] : nil
            dog.weeklyEnd = nil
            dog.skippedDays = nil
        }
    }

    private var hasWeeklyEnd: Binding<Bool> {
        Binding { dog.weeklyEnd != nil } set: { dog.weeklyEnd = $0 ? max(dog.stayStart, .now) : nil }
    }

    private var weekdayPicker: some View {
        HStack(spacing: 6) {
            ForEach(Dog.weekOrder, id: \.self) { weekday in
                let isOn = dog.weekdays?.contains(weekday) == true
                Button { dog.weekdays?.formSymmetricDifference([weekday]) } label: {
                    Text(Dog.weekdayName(weekday))
                        .foregroundStyle(isOn ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .background(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary), in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("星期\(Dog.weekdayName(weekday))")
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        // Without this, a tap anywhere in the row would press every button in it.
        .buttonStyle(.plain)
    }

    private func importReferences(_ items: [PhotosPickerItem]) async {
        importing = true
        problem = nil
        var failed = 0
        for item in items {
            if let data = try? await item.loadTransferable(type: Data.self),
               let image = ImageTools.decode(data), let jpeg = ImageTools.jpeg(image),
               let name = try? store.writeReference(jpeg) {
                added.append(name)
                dog.referenceFiles.append(name)
            } else { failed += 1 }
        }
        if failed > 0 { problem = "有 \(failed) 張照片無法加入。" }
        picked = []
        importing = false
    }
}

/// Lists the coming visits of a weekly dog, so single days can be canceled. Changes are kept only when the edit screen is saved.
private struct WeeklyDaysView: View {
    /// As far as the calendar goes.
    static let maxMonths = StayCalendar.monthsAhead
    @EnvironmentObject private var store: Store
    @Binding var dog: Dog
    @State private var months = 3

    var body: some View {
        let days = dog.usualVisits(from: .now, months: months)
        let byMonth = Dictionary(grouping: days) { StayCalendar.monthStart(of: $0) }
        Form {
            ForEach(byMonth.keys.sorted(), id: \.self) { month in
                Section {
                    ForEach(byMonth[month] ?? [], id: \.self) { day in
                        let isOff = store.daysOff.contains(DayOff(day))
                        let skipped = isOff || dog.isSkipped(day)
                        Toggle(isOn: Binding { !skipped } set: { dog.setSkipped(!$0, on: day) }) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(day, format: .dateTime.month().day().weekday(.wide))
                                    .strikethrough(skipped)
                                    .foregroundStyle(skipped ? .secondary : .primary)
                                if skipped { Text(isOff ? "不接狗狗" : "已取消").font(.footnote).foregroundStyle(.orange) }
                            }
                        }
                        .disabled(isOff)
                    }
                } header: { Text(month, format: .dateTime.year().month(.wide)) }
            }
            if months < Self.maxMonths {
                Section { Button("顯示更多日期") { months = min(months + 3, Self.maxMonths) } }
            }
        }
        .overlay {
            if days.isEmpty, months >= Self.maxMonths { ContentUnavailableView("沒有會來的日期", systemImage: "calendar") }
        }
        .safeAreaInset(edge: .top) {
            Text("關掉不會來的日期，回上一頁按「儲存」才會生效。")
                .font(.footnote).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity).padding(.vertical, 8).background(.bar)
        }
        .navigationTitle("調整來訪日期")
        .navigationBarTitleDisplayMode(.inline)
    }
}
