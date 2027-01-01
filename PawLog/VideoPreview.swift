import AVKit
import SwiftUI

/// Plays one video from the library, with room below for controls.
struct VideoPreview<Footer: View>: View {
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
