import Foundation

struct Dog: Identifiable, Codable, Hashable {
    var id = UUID()
    var name = ""
    var breed = ""
    var careNotes = ""
    var stayStart = Calendar.current.startOfDay(for: .now)
    var stayEnd = Calendar.current.date(byAdding: .day, value: 3, to: .now) ?? .now
    var updateIntervalHours = 6
    var lastUpdate: Date?
    /// 參考照片的檔名，實際檔案由 Store 管理。
    var referenceFiles: [String] = []

    /// 寄養期間（結束日當天整天都算）。
    func isStaying(at date: Date, calendar: Calendar = .current) -> Bool {
        let start = calendar.startOfDay(for: stayStart)
        let lastDay = calendar.startOfDay(for: stayEnd)
        guard let end = calendar.date(byAdding: .day, value: 1, to: lastDay) else { return false }
        return date >= start && date < end
    }

    var nextUpdateDue: Date {
        (lastUpdate ?? stayStart).addingTimeInterval(Double(updateIntervalHours) * 3600)
    }
}

enum CareKind: String, Codable, CaseIterable, Identifiable {
    case walk, meal, pee, poop, medicine, play, rest, note
    var id: String { rawValue }

    var title: String {
        switch self {
        case .walk: "散步"
        case .meal: "吃飯"
        case .pee: "尿尿"
        case .poop: "便便"
        case .medicine: "吃藥"
        case .play: "玩耍"
        case .rest: "休息"
        case .note: "備註"
        }
    }

    var symbol: String {
        switch self {
        case .walk: "figure.walk"
        case .meal: "fork.knife"
        case .pee: "drop.fill"
        case .poop: "leaf.fill"
        case .medicine: "pills.fill"
        case .play: "tennisball.fill"
        case .rest: "moon.zzz.fill"
        case .note: "square.and.pencil"
        }
    }
}

struct CareEvent: Identifiable, Codable, Hashable {
    var id = UUID()
    var dogID: UUID
    var kind: CareKind
    var date = Date.now
    var note = ""
}
