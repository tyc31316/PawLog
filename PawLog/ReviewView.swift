import AVFoundation
import Photos
import SwiftUI
import Vision
#if canImport(UIKit)
import UIKit
#endif

struct ReviewPhoto: Identifiable {
    let id: String
    let date: Date
    /// The photo, or a frame of the video.
    let image: CGImage
    /// nil for photos.
    var duration: TimeInterval?
    var dogIDs: Set<UUID>
    var isClear: Bool
    var isConfirmed: Bool
    var quality: Float
    var print: VNFeaturePrintObservation?
}

@MainActor
final class ReviewModel: ObservableObject {
    enum Phase: Equatable { case scanning(Int, Int), ready, failed(String) }
    @Published var phase = Phase.scanning(0, 0)
    @Published var photos: [ReviewPhoto] = []
    @Published var selected: Set<String> = []
    @Published var warnings: [String] = []

    func scan(for dog: Dog, store: Store) async {
        let status = await PhotoLibrary.requestAccess()
        guard status == .authorized || status == .limited else {
            phase = .failed("沒有照片權限。請到「設定」裡的「歐拉要上班」開啟照片存取。")
            return
        }
        if status == .limited { warnings.append("目前只能看到你允許的部分照片，新拍的照片可能不會出現。") }

        if !PhotoMatcher.canCompare { warnings.append("模擬器無法自動認狗，請手動標記；在 iPhone 上會自動比對。") }

        let since = dog.photosSince()
        let stills = PhotoLibrary.photos(since: since), videos = PhotoLibrary.videos(since: since)
        let assets = (stills + videos).sorted { ($0.creationDate ?? .now) > ($1.creationDate ?? .now) }
        if stills.count == PhotoLibrary.scanLimit { warnings.append("照片較多，只檢查最新的 \(PhotoLibrary.scanLimit) 張。") }
        if videos.count == PhotoLibrary.videoScanLimit { warnings.append("影片較多，只檢查最新的 \(PhotoLibrary.videoScanLimit) 部。") }

        let dogs = store.dogs
        let matcher = PhotoMatcher()
        do {
            let missing = try await matcher.loadReferences(Dictionary(uniqueKeysWithValues: dogs.map {
                ($0.id, $0.referenceFiles.map(store.referenceURL))
            }))
            let names = dogs.filter { missing.contains($0.id) && ($0.id == dog.id || $0.mayAppear(at: .now)) }.map(\.name)
            if !names.isEmpty { warnings.append("\(names.joined(separator: "、"))沒有參考照片，無法自動比對，請手動標記。") }
        } catch {
            phase = .failed("無法分析參考照片：\(error.localizedDescription)")
            return
        }

        var failures = 0
        for (index, asset) in assets.enumerated() {
            if Task.isCancelled { return }
            phase = .scanning(index + 1, assets.count)
            let date = asset.creationDate ?? .now
            let candidates = Set(dogs.filter { $0.mayAppear(at: date) }.map(\.id))
            let known = store.confirmed[asset.localIdentifier]
            do {
                guard let (found, loaded) = try await matcher.examine(asset) else { failures += 1; continue }
                guard found.dogCount > 0 || known != nil else { continue }
                var image = loaded ?? found.cover.flatMap { ImageTools.decode($0) }
                if image == nil { image = await PhotoLibrary.image(for: asset) }
                guard let image else { failures += 1; continue }
                let suggestions = await matcher.identify(found, candidates: candidates)
                photos.append(ReviewPhoto(
                    id: asset.localIdentifier, date: date, image: image, duration: asset.mediaType == .video ? asset.duration : nil,
                    dogIDs: known ?? Set(suggestions.map(\.dogID)),
                    isClear: suggestions.first { $0.dogID == dog.id }?.isClear ?? false,
                    isConfirmed: known != nil, quality: found.quality, print: found.print.flatMap(PhotoMatcher.unarchive)))
            } catch { failures += 1 }
        }
        if failures > 0 { warnings.append("有 \(failures) 個照片或影片無法讀取或分析。") }
        await matcher.pruneCache(references: Set(dogs.flatMap(\.referenceFiles)))

        let mine = photos.filter { $0.dogIDs.contains(dog.id) }
        let prints = Dictionary(uniqueKeysWithValues: photos.map { ($0.id, $0.print) })
        func ranked(_ items: [ReviewPhoto]) -> [RankedPhoto] {
            items.map { RankedPhoto(id: $0.id, date: $0.date, quality: $0.quality, isClear: $0.isClear || $0.isConfirmed) }
        }
        // Videos are picked separately, so one never pushes out a photo taken at the same moment.
        selected = Set(MatchRules.pick(
            ranked(mine.filter { $0.duration == nil }),
            isDuplicate: { a, b in
                guard let a = prints[a] ?? nil, let b = prints[b] ?? nil,
                      let distance = try? PhotoMatcher.distance(a, b) else { return false }
                return distance < 0.35
            }) + MatchRules.pick(ranked(mine.filter { $0.duration != nil }), limit: 1))
        phase = .ready
    }

    func toggle(_ dogID: UUID, on photoID: String, current: UUID) {
        guard let i = photos.firstIndex(where: { $0.id == photoID }) else { return }
        photos[i].dogIDs.formSymmetricDifference([dogID])
        photos[i].isConfirmed = true
        // Deselect only when this dog's tag is removed; changing another dog's tag has no effect.
        if dogID == current && !photos[i].dogIDs.contains(current) { selected.remove(photoID) }
    }

    /// Selected photos tagged with this dog count as confirmed, along with photos whose tags were changed by hand.
    /// Selected photos without this dog's tag are not recorded, so a wrong tag is never saved as confirmed.
    func assignments(for current: UUID) -> [String: Set<UUID>] {
        Dictionary(uniqueKeysWithValues: photos
            .filter { $0.isConfirmed || (selected.contains($0.id) && $0.dogIDs.contains(current)) }
            .map { ($0.id, $0.dogIDs) })
    }
}

struct ReviewView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.showDogList) private var showDogList
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var model = ReviewModel()
    @State private var draft = ""
    /// The AI writing in progress; nil when idle.
    @State private var writing: Task<Void, Never>?
    /// Why the AI could not write the draft.
    @State private var writingError: String?
    @State private var status: String?
    /// Why the photos could not be put in the album; shown as an alert.
    @State private var albumError: String?
    @State private var working = false
    /// When preparation of this update began; photos taken later are left for the next one.
    @State private var startedAt = Date.now
    @State private var leftApp = false
    @State private var askingIfSent = false
    /// The video being previewed.
    @State private var previewing: VideoID?
    @State private var player: AVPlayer?
    let dog: Dog

    private struct VideoID: Identifiable { let id: String }

    var body: some View {
        NavigationStack {
            Group {
                switch model.phase {
                case .scanning(let done, let total):
                    ProgressView(total == 0 ? "正在準備" : "正在看照片和影片 \(done)/\(total)",
                                 value: Double(done), total: Double(max(total, 1))).padding(40)
                case .failed(let message):
                    ContentUnavailableView("無法挑選照片和影片", systemImage: "photo.badge.exclamationmark", description: Text(message))
                case .ready:
                    content
                }
            }
            .navigationTitle("更新 \(dog.name)")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("關閉") { dismiss() } } }
        }
        .sheet(item: $previewing, onDismiss: {
            player?.pause()
            player = nil
            askIfSent()
        }) { video in
            // Looked up each time, so the name changes along with the tags.
            if let photo = model.photos.first(where: { $0.id == video.id }) {
                VideoPreview(id: photo.id, date: photo.date, player: $player) {
                    HStack {
                        Text("這是誰？").foregroundStyle(.secondary)
                        Spacer()
                        tagMenu(photo)
                    }
                }
            }
        }
        .alert("照片和影片沒能放進相簿", isPresented: Binding(get: { albumError != nil }, set: { if !$0 { albumError = nil } })) {
            Button("仍要打開 Rover", action: handOff)
            Button("取消", role: .cancel) {}
        } message: {
            Text("文字已經複製好了。\(albumError ?? "")")
        }
        .sentAlert(isPresented: $askingIfSent, dogName: dog.name) {
            store.confirmPending()
            dismiss()
            showDogList()
        } notYet: {}
        .onChange(of: scenePhase) {
            // Only .background means the app was left; .inactive also happens for Control Center or a system prompt.
            if scenePhase == .background { leftApp = true }
            else if scenePhase == .active { askIfSent() }
        }
        // Closing this screen without confirming gives up this update, so it is not asked about again.
        .onDisappear {
            writing?.cancel()
            store.discardPending()
        }
        .task {
            startedAt = .now
            // Used as is if the AI can't write one.
            draft = DraftWriter.draft(dog: dog, events: newEvents)
            await model.scan(for: dog, store: store)
            if model.phase == .ready, !model.selected.isEmpty, !Task.isCancelled { startWriting() }
        }
    }

    private var content: some View {
        let mine = model.photos.filter { $0.dogIDs.contains(dog.id) }
        let rest = model.photos.filter { !$0.dogIDs.contains(dog.id) }
        return ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                ForEach(model.warnings, id: \.self) {
                    Label($0, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.orange)
                }
                Text("可能是 \(dog.name)（已選 \(model.selected.count) 個）").font(.headline)
                Text("點照片或影片選取，標籤不對也可以直接選。想改標籤時，用下方的名字選單。點影片中間的播放鍵可以先看內容。").font(.footnote).foregroundStyle(.secondary)
                if mine.isEmpty { Text("這段時間沒有找到牠的照片或影片。").foregroundStyle(.secondary) }
                grid(mine)
                if !rest.isEmpty {
                    Text("其他有狗的照片和影片").font(.headline)
                    grid(rest)
                }
                Divider()
                HStack {
                    Text("更新文字").font(.headline)
                    Spacer()
                    if writing == nil {
                        Button("用 AI 重寫", systemImage: "sparkles", action: startWriting).disabled(model.selected.isEmpty)
                    } else {
                        Button("停止", action: stopWriting)
                    }
                }
                TextEditor(text: $draft).frame(minHeight: 180).padding(8)
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(.quaternary))
                    .disabled(writing != nil).opacity(writing == nil ? 1 : 0.3)
                    .overlay { if writing != nil { ProgressView("AI 正在看選取的照片和影片") } }
                if let writingError {
                    Label(writingError, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.orange)
                }
                Text("AI 只在手機上看選取的照片和影片，可能會看錯；條列的項目來自你的紀錄。改選照片後可以重寫，會取代目前的文字。送出前請再看一次。")
                    .font(.footnote).foregroundStyle(.secondary)
                if let status { Text(status).font(.footnote) }
                actions
            }
            .padding()
        }
    }

    @ViewBuilder private var actions: some View {
        Button { Task { await send() } } label: {
            Text("複製文字、存相片並打開 Rover").frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent).disabled(working || writing != nil)
        Text("選取的照片和影片會放進「\(PhotoLibrary.albumName)」相簿，取代上一次的內容。")
            .font(.footnote).foregroundStyle(.secondary)
    }

    private func grid(_ photos: [ReviewPhoto]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 105), spacing: 10)], spacing: 14) {
            ForEach(photos) { photo in
                let isSelected = model.selected.contains(photo.id)
                VStack(spacing: 4) {
                    PhotoTile(image: photo.image, date: photo.date, duration: photo.duration, isSelected: isSelected) {
                        model.selected.formSymmetricDifference([photo.id])
                    }
                    .overlay { if photo.duration != nil { playButton(photo) } }
                    tagMenu(photo).font(.caption)
                }
            }
        }
    }

    /// Asks after coming back to the app. An alert can't appear over the video preview, so it then waits until that closes.
    private func askIfSent() {
        guard leftApp, previewing == nil else { return }
        leftApp = false
        askingIfSent = store.pending != nil
    }

    /// Covers only the middle of the tile, so tapping elsewhere still selects the video.
    private func playButton(_ photo: ReviewPhoto) -> some View {
        Button { previewing = VideoID(id: photo.id) } label: {
            Image(systemName: "play.circle.fill").font(.largeTitle)
                .foregroundStyle(.white, .black.opacity(0.55))
                .frame(width: 48, height: 48).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(working)
        .accessibilityLabel("播放影片，\(photo.date.formatted(date: .omitted, time: .shortened))")
    }

    private func tagMenu(_ photo: ReviewPhoto) -> some View {
        Menu {
            ForEach(store.dogs) { other in
                Button { model.toggle(other.id, on: photo.id, current: dog.id) } label: {
                    if photo.dogIDs.contains(other.id) { Label(other.name, systemImage: "checkmark") }
                    else { Text(other.name) }
                }
            }
        } label: { Text(label(photo)).lineLimit(1) }
    }

    private func label(_ photo: ReviewPhoto) -> String {
        let names = store.dogs.filter { photo.dogIDs.contains($0.id) }.map(\.name).joined(separator: "、")
        if names.isEmpty { return "是誰？" }
        // Mark uncertainty only on this dog's photos, because isClear is calculated for this dog.
        return photo.dogIDs.contains(dog.id) && !photo.isClear && !photo.isConfirmed ? "\(names)？" : names
    }

    private var newEvents: [CareEvent] { store.events(for: dog.id, since: dog.lastUpdate ?? dog.firstMoment) }

    /// Replaces the draft with one written from the selected photos and videos. If that fails, the draft stays as it is.
    private func startWriting() {
        writingError = nil
        let selected = model.photos.filter { model.selected.contains($0.id) }.sorted { $0.date < $1.date }
        writing = Task {
            var result: String?, problem: String?
            do {
                let media = await media(from: AIWriter.spread(selected, count: AIWriter.mediaLimit))
                try Task.checkCancellation()
                result = try await AIWriter.write(dogName: dog.name, breed: dog.breed, media: media)
            } catch let failure as AIWriter.Failure {
                problem = failure.message
            } catch {
                problem = "AI 沒能寫出更新文字，請再試一次，或直接修改目前的文字。"
            }
            // After a stop, another writing may already be running, so change nothing.
            guard !Task.isCancelled else { return }
            if let result { draft = DraftWriter.draft(dog: dog, events: newEvents, opening: result) }
            writingError = problem
            writing = nil
        }
    }

    private func stopWriting() {
        writing?.cancel()
        writing = nil
    }

    /// Videos are read again for more frames, because the review keeps only one.
    private func media(from photos: [ReviewPhoto]) async -> [AIWriter.Media] {
        var media: [AIWriter.Media] = []
        for photo in photos {
            if Task.isCancelled { break }
            var images = [photo.image]
            if photo.duration != nil {
                let frames = AIWriter.spread(await PhotoLibrary.frames(forID: photo.id), count: AIWriter.framesPerVideo)
                if !frames.isEmpty { images = frames }
            }
            media.append(.init(images: images, isVideo: photo.duration != nil, hasOtherDogs: photo.dogIDs.count > 1))
        }
        return media
    }

    /// Rover has no public app link; rover.com URLs only open the website.
    /// Try rover:// first (not confirmed by official docs), then fall back to the App Store page, which has an Open button.
    private func openRover() {
        openURL(URL(string: "rover://")!) { opened in
            guard !opened else { return }
            openURL(URL(string: "itms-apps://apps.apple.com/app/id547320928")!) { openedStore in
                if !openedStore { status = "無法自動打開 Rover，請從主畫面打開。文字已經複製好了。" }
            }
        }
    }

    /// Copies the text, fills the album, then opens Rover. If the album fails, asks before leaving the app.
    /// The update is recorded as sent only after you confirm it when you come back.
    private func send() async {
        working = true
        defer { working = false }
        status = nil
        #if canImport(UIKit)
        UIPasteboard.general.string = draft
        #endif
        let ids = Array(model.selected)
        do {
            // Also with nothing selected, so the album never shows photos from an earlier update.
            try await PhotoLibrary.fillAlbum(with: ids)
        } catch {
            albumError = error.localizedDescription
            return
        }
        status = ids.isEmpty ? "文字已複製，這次沒有選照片或影片。"
            : "文字已複製，\(ids.count) 個照片和影片已放進「\(PhotoLibrary.albumName)」相簿。"
        handOff()
    }

    private func handOff() {
        store.setPending(.init(dogID: dog.id, assignments: model.assignments(for: dog.id), date: startedAt))
        openRover()
    }
}

extension View {
    /// Asks whether the update prepared for Rover was sent.
    func sentAlert(isPresented: Binding<Bool>, dogName: String, sent: @escaping () -> Void, notYet: @escaping () -> Void) -> some View {
        alert("\(dogName) 的更新傳了嗎？", isPresented: isPresented) {
            Button("傳了", action: sent).keyboardShortcut(.defaultAction)
            Button("還沒", role: .cancel, action: notYet)
        } message: {
            Text("按「傳了」會記錄這次更新，並重新計算提醒時間。")
        }
    }
}
