import SwiftUI

/// A month grid showing which dogs stay on which days, with the selected day's dogs below.
struct StayCalendarView: View {
    @EnvironmentObject private var store: Store
    /// The month shown is always the one containing this day.
    @State private var selected = Calendar.current.startOfDay(for: .now)
    private let calendar = Calendar.current

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 60)) { context in
                let today = calendar.startOfDay(for: max(context.date, .now))
                List {
                    Section {
                        VStack(spacing: 8) {
                            monthHeader
                            MonthGrid(dogs: store.dogs, today: today, selected: $selected)
                        }
                        .buttonStyle(.plain)
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                        .simultaneousGesture(DragGesture(minimumDistance: 40).onEnded { drag in
                            let x = drag.translation.width
                            if abs(x) > 60, abs(x) > abs(drag.translation.height) * 2 { moveMonth(by: x < 0 ? 1 : -1) }
                        })
                    }
                    .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
                    daySection
                }
                .contentMargins(.top, 8, for: .scrollContent)
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Button("今天") { selected = today }.disabled(selected == today)
                    }
                }
            }
            .navigationTitle("行事曆")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: UUID.self) { DogDetailView(dogID: $0) }
        }
    }

    private var monthHeader: some View {
        HStack {
            Button { moveMonth(by: -1) } label: { Image(systemName: "chevron.left").frame(width: 44, height: 36).contentShape(Rectangle()) }
                .accessibilityLabel("上個月")
            Spacer()
            Text(selected, format: .dateTime.year().month(.wide)).font(.headline)
            Spacer()
            Button { moveMonth(by: 1) } label: { Image(systemName: "chevron.right").frame(width: 44, height: 36).contentShape(Rectangle()) }
                .accessibilityLabel("下個月")
        }
    }

    private var daySection: some View {
        let dogs = StayCalendar.dogs(store.dogs, on: selected)
        return Section {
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
                            let days = dog.stayDays()
                            if days.lowerBound == selected { tag("抵達", symbol: "arrow.down.right", color: .green) }
                            if days.upperBound == selected { tag("離開", symbol: "house", color: .orange) }
                        }
                        .font(.caption)
                    }
                }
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
    private func moveMonth(by months: Int) {
        guard let month = calendar.date(byAdding: .month, value: months, to: StayCalendar.monthStart(of: selected)) else { return }
        selected = calendar.isDate(month, equalTo: .now, toGranularity: .month) ? calendar.startOfDay(for: .now) : month
    }
}

private struct MonthGrid: View {
    let dogs: [Dog]
    let today: Date
    @Binding var selected: Date
    @ScaledMetric(relativeTo: .caption2) private var laneHeight: CGFloat = 16
    private let calendar = Calendar.current
    private let numberHeight: CGFloat = 30
    private static let maxLines = 4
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
        let lanes = (bars.map(\.lane).max() ?? 0) + 1
        let shown = StayCalendar.shownLanes(bars, maxLines: Self.maxLines)
        // When the dogs don't all fit, one more line shows "+n".
        let lines = max(1, shown < lanes ? shown + 1 : shown)
        return HStack(spacing: 0) {
            ForEach(Array(week.enumerated()), id: \.element) { column, day in
                dayButton(day, hidden: bars.filter { $0.lane >= shown && $0.columns.contains(column) }.count)
            }
        }
        .overlay {
            GeometryReader { proxy in
                let width = proxy.size.width / 7
                ForEach(bars.filter { $0.lane < shown }) { bar in
                    barView(bar)
                        .frame(width: width * CGFloat(bar.columns.count) - 2, height: laneHeight - 2)
                        .offset(x: width * CGFloat(bar.columns.lowerBound) + 1,
                                y: numberHeight + CGFloat(bar.lane) * laneHeight)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .frame(height: numberHeight + CGFloat(lines) * laneHeight + 4)
    }

    private func dayButton(_ day: Date, hidden: Int) -> some View {
        let isSelected = day == selected
        let inMonth = calendar.isDate(day, equalTo: selected, toGranularity: .month)
        let names = StayCalendar.dogs(dogs, on: day).map(\.name)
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
                if hidden > 0 { Text("+\(hidden)").font(.caption2).foregroundStyle(.secondary).frame(height: laneHeight) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(Text(day, format: .dateTime.month().day().weekday(.wide)))
        .accessibilityValue(names.isEmpty ? "沒有狗狗" : names.joined(separator: "、"))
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
