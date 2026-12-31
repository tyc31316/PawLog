import SwiftUI

/// A square photo or video in a grid, with a selection mark. The mark is hidden when isSelected is nil.
struct PhotoTile: View {
    let image: CGImage?
    let date: Date
    let duration: TimeInterval?
    let isSelected: Bool?
    var isFavorite = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Color.clear.aspectRatio(1, contentMode: .fit)
                .background(.quaternary)
                .overlay { if let image { Image(decorative: image, scale: 1).resizable().scaledToFill() } }
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .contentShape(Rectangle())
                .overlay(alignment: .topTrailing) {
                    if let isSelected {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .font(.title3).foregroundStyle(.white, isSelected ? Color.accentColor : .clear)
                            .shadow(radius: 2).padding(6)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if isFavorite { Image(systemName: "heart.fill").font(.caption).foregroundStyle(.white).shadow(radius: 2).padding(8) }
                }
                .overlay(alignment: .bottomLeading) {
                    if let duration {
                        Label(Self.length(duration), systemImage: "video.fill")
                            .font(.caption2.monospacedDigit()).foregroundStyle(.white)
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            .background(.black.opacity(0.55), in: Capsule()).padding(6)
                    }
                }
        }
        .buttonStyle(.plain)
        .disabled(isSelected == nil)
        .accessibilityLabel("\(duration.map { "影片 \(Self.length($0))" } ?? "照片")，\(date.formatted(date: .omitted, time: .shortened))\(isFavorite ? "，喜好項目" : "")")
        .accessibilityAddTraits(isSelected == true ? .isSelected : [])
    }

    private static func length(_ seconds: TimeInterval) -> String {
        Duration.seconds(seconds.rounded()).formatted(.time(pattern: .minuteSecond))
    }
}
