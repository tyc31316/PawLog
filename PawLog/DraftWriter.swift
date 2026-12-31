import Foundation

/// Builds the English draft. Logged events are listed exactly as recorded: anything not logged (such as whether medicine was given) never appears here.
enum DraftWriter {
    /// `opening` is the text AIWriter wrote from the photos; without it, a fixed greeting is used.
    static func draft(dog: Dog, events: [CareEvent], opening: String? = nil) -> String {
        let events = events.filter { $0.dogID == dog.id }.sorted { $0.date < $1.date }
        func count(_ kind: CareKind) -> Int { events.filter { $0.kind == kind }.count }
        func times(_ n: Int) -> String { n == 1 ? "once" : n == 2 ? "twice" : "\(n) times" }

        var lines: [String] = []
        if count(.walk) > 0 { lines.append("• Walks: \(count(.walk))") }
        if count(.meal) > 0 { lines.append("• Meals: \(count(.meal))") }
        if count(.pee) > 0 { lines.append("• Peed \(times(count(.pee)))") }
        if count(.poop) > 0 { lines.append("• Pooped \(times(count(.poop)))") }
        if count(.medicine) > 0 { lines.append("• Medication given \(times(count(.medicine)))") }
        if count(.play) > 0 { lines.append("• Had some playtime") }
        if count(.rest) > 0 { lines.append("• Got some rest") }
        lines += events.map { $0.note.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.map { "• \($0)" }

        if let opening { return lines.isEmpty ? opening : opening + "\n\n" + lines.joined(separator: "\n") }
        if events.isEmpty { lines.append("Here are some new photos!") }
        return (["Hi! Here's an update on \(dog.name) 🐾"] + lines).joined(separator: "\n")
    }
}
