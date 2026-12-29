import Foundation

enum DraftLanguage: String, CaseIterable, Identifiable {
    case english = "English", chinese = "中文"
    var id: String { rawValue }
}

/// Writes the draft only from logged events: anything not logged (such as whether medicine was given) never appears.
enum DraftWriter {
    static func draft(dog: Dog, events: [CareEvent], language: DraftLanguage) -> String {
        let events = events.filter { $0.dogID == dog.id }.sorted { $0.date < $1.date }
        func count(_ kind: CareKind) -> Int { events.filter { $0.kind == kind }.count }
        let notes = events.map { $0.note.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        var lines: [String] = []

        switch language {
        case .english:
            func times(_ n: Int) -> String { n == 1 ? "once" : n == 2 ? "twice" : "\(n) times" }
            lines.append("Hi! Here's an update on \(dog.name) 🐾")
            if count(.walk) > 0 { lines.append("• Walks: \(count(.walk))") }
            if count(.meal) > 0 { lines.append("• Meals: \(count(.meal))") }
            if count(.pee) > 0 { lines.append("• Peed \(times(count(.pee)))") }
            if count(.poop) > 0 { lines.append("• Pooped \(times(count(.poop)))") }
            if count(.medicine) > 0 { lines.append("• Medication given \(times(count(.medicine)))") }
            if count(.play) > 0 { lines.append("• Had some playtime") }
            if count(.rest) > 0 { lines.append("• Got some rest") }
            lines += notes.map { "• \($0)" }
            if events.isEmpty { lines.append("Here are some new photos!") }
        case .chinese:
            lines.append("嗨！跟你更新一下 \(dog.name) 的近況 🐾")
            for kind in CareKind.allCases where kind != .note && count(kind) > 0 {
                lines.append("• \(kind.title) \(count(kind)) 次")
            }
            lines += notes.map { "• \($0)" }
            if events.isEmpty { lines.append("分享幾張新照片給你！") }
        }
        return lines.joined(separator: "\n")
    }
}
