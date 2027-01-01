import AVKit
import SwiftUI

/// Plays one video from the library, with room below for controls.
private struct VideoPreview<Footer: View>: View {
    @Environment(\.dismiss) private var dismiss
    let id: String
    let date: Date
    /// Owned by the presenting view, which stops it when the sheet closes. onDisappear here may also run
    /// when the player goes full screen, where it must keep playing.
    @Binding var player: AVPlayer?
    @ViewBuilder let footer: Footer
    @State private var failed = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Group {
                    if let player {
                        VideoPlayer(player: player)
                    } else if failed {
                        ContentUnavailableView("無法播放影片", systemImage: "video.slash",
                                               description: Text("影片可能已經刪除，或還在 iCloud 上而目前沒有網路。"))
                    } else {
                        ProgressView("正在載入影片")
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                footer.padding(.horizontal).padding(.bottom)
            }
            .navigationTitle(date.formatted(date: .abbreviated, time: .shortened))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("關閉") { dismiss() } } }
        }
        .task {
            guard player == nil else { return }
            failed = false
            let video = await PhotoLibrary.video(forID: id)
            // Closed while loading.
            guard !Task.isCancelled else { return }
            guard let video else { failed = true; return }
            let loaded = AVPlayer(playerItem: AVPlayerItem(asset: video))
            player = loaded
            loaded.play()
        }
    }
}

struct PreviewedVideo: Identifiable {
    let id: String
    let date: Date
}

/// Starts the preview of a video tile. Covers only the middle of the tile, so tapping elsewhere still selects the video.
struct VideoPlayButton: View {
    let date: Date
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "play.circle.fill").font(.largeTitle)
                .foregroundStyle(.white, .black.opacity(0.55))
                .frame(width: 48, height: 48).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("播放影片，\(date.formatted(date: .omitted, time: .shortened))")
    }
}

private struct VideoPreviewSheet<TagMenu: View>: ViewModifier {
    @Binding var video: PreviewedVideo?
    let onClose: () -> Void
    let tagMenu: (String) -> TagMenu
    @State private var player: AVPlayer?

    func body(content: Content) -> some View {
        content.sheet(item: $video, onDismiss: {
            player?.pause()
            player = nil
            onClose()
        }) { video in
            VideoPreview(id: video.id, date: video.date, player: $player) {
                HStack {
                    Text("這是誰？").foregroundStyle(.secondary)
                    Spacer()
                    tagMenu(video.id)
                }
            }
        }
    }
}

extension View {
    /// Plays a video in a sheet, with a menu below to correct its dog tags. tagMenu gets the video's ID.
    func videoPreview(_ video: Binding<PreviewedVideo?>, onClose: @escaping () -> Void = {},
                      @ViewBuilder tagMenu: @escaping (String) -> some View) -> some View {
        modifier(VideoPreviewSheet(video: video, onClose: onClose, tagMenu: tagMenu))
    }
}
