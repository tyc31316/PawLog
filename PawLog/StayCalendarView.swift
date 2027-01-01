import SwiftUI

/// A month grid showing which dogs stay on which days, with the selected day's dogs below.
struct StayCalendarView: View {
    @EnvironmentObject private var store: Store
    @Binding var path: NavigationPath
    /// The month shown is always the one containing this day.
    @State private var selected = Calendar.current.startOfDay(for: .now)
    @State private var editing: DaysOffEdit?
    private let calendar = Calendar.current

    var body: some View {
        NavigationStack(path: $path) {
            TimelineView(.periodic(from: .now, by: 60)) { context in
                let today = calendar.startOfDay(for: max(context.date, .now))
                List {
                    Section {
                        VStack(spacing: 8) {
                            monthHeader(today: today)
                            MonthGrid(dogs: store.dogs, daysOff: store.daysOff, today: today, selected: $selected)
                        }
                        .buttonStyle(.plain)
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                        .simultaneousGesture(DragGesture(minimumDistance: 40).onEnded { drag in
                            let x = drag.translation.width
                            if abs(x) > 60, abs(x) > abs(drag.translation.height) * 2 { moveMonth(by: x < 0 ? 1 : -1, today: today) }
                        })
                    }
                    .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
                    daySection(today: today)
                }
                .contentMargins(.top, 8, for: .scrollContent)
                // A new month may have begun while the app was open.
                .onChange(of: today) { if !StayCalendar.range(today: today).contains(selected) { selected = today } }
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Button("今天") { selected = today }.disabled(selected == today)
                    }
                }
            }
            .navigationTitle("行事曆")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: UUID.self) { DogDetailView(dogID: $0) }
            .sheet(item: $editing) { DaysOffView(edit: $0) }
        }
    }

    private func monthHeader(today: Date) -> some View {
        HStack {
            Button { moveMonth(by: -1, today: today) } label: { Image(systemName: "chevron.left").frame(width: 44, height: 36).contentShape(Rectangle()) }
                .accessibilityLabel("上個月")
                .disabled(monthStart(-1, today: today) == nil)
            Spacer()
            Text(selected, format: .dateTime.year().month(.wide)).font(.headline)
            Spacer()
            Button { moveMonth(by: 1, today: today) } label: { Image(systemName: "chevron.right").frame(width: 44, height: 36).contentShape(Rectangle()) }
                .accessibilityLabel("下個月")
                .disabled(monthStart(1, today: today) == nil)
        }
    }

    private func daySection(today: Date) -> some View {
        let dogs = StayCalendar.dogs(store.dogs, on: selected)
        let isOff = store.daysOff.contains(DayOff(selected))
        return Section {
            if isOff {
                HStack(spacing: 8) {
                    Image(systemName: "nosign").accessibilityHidden(true)
                    Text("這天不接狗狗")
                }
                .foregroundStyle(.red)
            }
            if dogs.isEmpty { Text("這天沒有狗狗").foregroundStyle(.secondary) }
            ForEach(dogs) { dog in
                NavigationLink(value: dog.id) {
                    HStack(spacing: 12) {
                        DogAvatar(dog: dog, size: 40)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(dog.name).font(.headline)
                            Text(stayText(dog)).font(.subheadline).foregroundStyle(.secondary)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 3) {
                            if dog.isWeekly { tag("每週固定", symbol: "repeat", color: .blue) }
                            else {
                                let days = dog.stayDays()
                                if days.lowerBound == selected { tag("抵達", symbol: "arrow.down.right", color: .green) }
                                if days.upperBound == selected { tag("離開", symbol: "house", color: .orange) }
                            }
                        }
                        .font(.caption)
                    }
                }
            }
            // Days off are added from the home screen; here they can only be taken back.
            if isOff, selected >= today {
                Button("恢復接狗狗…") { editing = DaysOffEdit(day: selected, isRemoving: true) }
            }
        } header: {
            HStack {
                Text(selected, format: .dateTime.month().day().weekday(.wide))
                Spacer()
                if !dogs.isEmpty { Text("\(dogs.count) 隻") }
            }
        }
    }

    /// The dates as drawn on the calendar, so a stay ended early shows the day it really ended.
    private func stayText(_ dog: Dog) -> String {
        var dog = dog
        dog.stayEnd = dog.stayDays().upperBound
        return dog.stayText
    }

    /// Not a Label, because a list spreads out a label's icon and text and moves the row separator.
    private func tag(_ title: String, symbol: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).accessibilityHidden(true)
            Text(title)
        }
        .foregroundStyle(color)
    }

    /// Shows another month, selecting today if it is in that month and the first day otherwise.
    private func moveMonth(by months: Int, today: Date) {
        guard let month = monthStart(months, today: today) else { return }
        selected = calendar.isDate(month, equalTo: today, toGranularity: .month) ? today : month
    }

    /// The start of the month that many months from the one shown; nil if the calendar doesn't go that far.
    private func monthStart(_ months: Int, today: Date) -> Date? {
        calendar.date(byAdding: .month, value: months, to: StayCalendar.monthStart(of: selected))
            .flatMap { StayCalendar.range(today: today).contains($0) ? $0 : nil }
    }
}

private struct MonthGrid: View {
    let dogs: [Dog]
    let daysOff: Set<DayOff>
    let today: Date
    @Binding var selected: Date
    @ScaledMetric(relativeTo: .caption2) private var laneHeight: CGFloat = 16
    private let calendar = Calendar.current
    private let numberHeight: CGFloat = 30
    private static let colors: [Color] = [.blue, .orange, .green, .pink, .purple, .teal, .brown, .indigo]

    var body: some View {
        let weeks = StayCalendar.weeks(of: selected)
        let bars = weeks.map { StayCalendar.bars(dogs, week: $0) }
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(weeks.first ?? [], id: \.self) { day in
                    Text(day, format: .dateTime.weekday(.narrow))
                        .font(.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                }
            }
            .accessibilityHidden(true)
            ForEach(Array(zip(weeks, bars)), id: \.0) { week, bars in
                Divider()
                weekRow(week, bars: bars)
            }
        }
    }

    private func weekRow(_ week: [Date], bars: [StayCalendar.Bar]) -> some View {
        // The row grows with its dogs, so every one of them is shown.
        let lanes = (bars.map(\.lane).max() ?? 0) + 1
        return HStack(spacing: 0) {
            ForEach(week, id: \.self) { dayButton($0) }
        }
        .overlay {
            GeometryReader { proxy in
                let width = proxy.size.width / 7
                ForEach(bars) { bar in
                    barView(bar)
                        .frame(width: width * CGFloat(bar.columns.count) - 2, height: laneHeight - 2)
                        .offset(x: width * CGFloat(bar.columns.lowerBound) + 1,
                                y: numberHeight + CGFloat(bar.lane) * laneHeight)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .frame(height: numberHeight + CGFloat(lanes) * laneHeight + 4)
    }

    private func dayButton(_ day: Date) -> some View {
        let isSelected = day == selected
        let inMonth = calendar.isDate(day, equalTo: selected, toGranularity: .month)
        let names = StayCalendar.dogs(dogs, on: day).map(\.name)
        let isOff = daysOff.contains(DayOff(day))
        return Button { selected = day } label: {
            VStack(spacing: 0) {
                Text("\(calendar.component(.day, from: day))")
                    .font(.system(size: 15, weight: day == today ? .bold : .regular))
                    .foregroundStyle(isSelected ? AnyShapeStyle(.white) : day == today ? AnyShapeStyle(.tint)
                                     : inMonth ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
                    .frame(width: 26, height: 26)
                    .background { if isSelected { Circle().fill(.tint) } }
                    .frame(height: numberHeight)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { if isOff { Rectangle().fill(.red.opacity(inMonth ? 0.12 : 0.05)) } }
            .overlay(alignment: .topTrailing) {
                if isOff {
                    Image(systemName: "nosign").font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.red.opacity(inMonth ? 1 : 0.4)).padding(3)
                }
            }
            .contentShape(Rectangle())
        }
        .disabled(!StayCalendar.range(today: today).contains(day))
        .accessibilityLabel(Text(day, format: .dateTime.month().day().weekday(.wide)))
        .accessibilityValue((isOff ? "不接狗狗，" : "") + (names.isEmpty ? "沒有狗狗" : names.joined(separator: "、")))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func barView(_ bar: StayCalendar.Bar) -> some View {
        // Colors follow the order dogs were added, so dogs added one after another look different.
        let index = dogs.firstIndex { $0.id == bar.dogID } ?? 0
        let leading: CGFloat = bar.isStart ? 4 : 0, trailing: CGFloat = bar.isEnd ? 4 : 0
        return Text(dogs[index].name)
            .font(.caption2).lineLimit(1)
            .padding(.horizontal, 3)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(Self.colors[index % Self.colors.count].opacity(0.3),
                        in: UnevenRoundedRectangle(topLeadingRadius: leading, bottomLeadingRadius: leading,
                                                   bottomTrailingRadius: trailing, topTrailingRadius: trailing))
    }
}
