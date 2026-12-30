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
            phase = .failed("沒有照片權限。請到「設定」裡的「狗狗日誌」開啟照片存取。")
            return
        }
        if status == .limited { warnings.append("目前只能看到你允許的部分照片，新拍的照片可能不會出現。") }

        if !PhotoMatcher.canCompare { warnings.append("模擬器無法自動認狗，請手動標記；在 iPhone 上會自動比對。") }

        let since = dog.lastUpdate ?? max(dog.stayStart, Date.now.addingTimeInterval(-86_400))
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
            let names = dogs.filter { missing.contains($0.id) && ($0.id == dog.id || $0.isStaying(at: .now)) }.map(\.name)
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
            let candidates = Set(dogs.filter { $0.isStaying(at: date) }.map(\.id))
            let isVideo = asset.mediaType == .video
            do {
                let result: PhotoAnalysis, image: CGImage
                if isVideo {
                    let checked = try await matcher.analyze(video: PhotoLibrary.frames(for: asset), candidates: candidates)
                    guard let cover = checked.cover else { failures += 1; continue }
                    (result, image) = (checked.result, cover)
                } else {
                    guard let still = await PhotoLibrary.image(for: asset) else { failures += 1; continue }
                    (result, image) = (try await matcher.analyze(still, candidates: candidates), still)
                }
                let known = store.confirmed[asset.localIdentifier]
                guard result.dogCount > 0 || known != nil else { continue }
                photos.append(ReviewPhoto(
                    id: asset.localIdentifier, date: date, image: image, duration: isVideo ? asset.duration : nil,
                    dogIDs: known ?? Set(result.suggestions.map(\.dogID)),
                    isClear: result.suggestions.first { $0.dogID == dog.id }?.isClear ?? false,
                    isConfirmed: known != nil, quality: result.quality, print: result.wholePrint))
            } catch { failures += 1 }
        }
        if failures > 0 { warnings.append("有 \(failures) 個照片或影片無法讀取或分析。") }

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
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var model = ReviewModel()
    @AppStorage("draftLanguage") private var language = DraftLanguage.english
    @State private var draft = ""
    @State private var status: String?
    /// Why the photos could not be put in the album; shown as an alert.
    @State private var albumError: String?
    @State private var working = false
    /// When preparation of this update began; photos taken later are left for the next one.
    @State private var startedAt = Date.now
    @State private var leftApp = false
    @State private var askingIfSent = false
    let dog: Dog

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
        .alert("照片和影片沒能放進相簿", isPresented: Binding(get: { albumError != nil }, set: { if !$0 { albumError = nil } })) {
            Button("仍要打開 Rover", action: handOff)
            Button("取消", role: .cancel) {}
        } message: {
            Text("文字已經複製好了。\(albumError ?? "")")
        }
        .sentAlert(isPresented: $askingIfSent, dogName: dog.name) {
            store.confirmPending()
            dismiss()
        } notYet: {}
        .onChange(of: scenePhase) {
            // Only .background means the app was left; .inactive also happens for Control Center or a system prompt.
            if scenePhase == .background { leftApp = true }
            else if scenePhase == .active, leftApp {
                leftApp = false
                askingIfSent = store.pending != nil
            }
        }
        // Closing this screen without confirming gives up this update, so it is not asked about again.
        .onDisappear { store.discardPending() }
        .task {
            startedAt = .now
            writeDraft()
            await model.scan(for: dog, store: store)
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
                Text("點照片或影片選取，標籤不對也可以直接選。想改標籤時，用下方的名字選單。").font(.footnote).foregroundStyle(.secondary)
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
                    Picker("語言", selection: $language) {
                        ForEach(DraftLanguage.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .onChange(of: language) { writeDraft() }
                }
                TextEditor(text: $draft).frame(minHeight: 180).padding(8)
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(.quaternary))
                Text("草稿只包含你記錄過的事。送出前請再看一次。").font(.footnote).foregroundStyle(.secondary)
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
        .buttonStyle(.borderedProminent).disabled(working)
        Text("選取的照片和影片會放進「\(PhotoLibrary.albumName)」相簿，取代上一次的內容。")
            .font(.footnote).foregroundStyle(.secondary)
    }

    private func grid(_ photos: [ReviewPhoto]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 105), spacing: 10)], spacing: 14) {
            ForEach(photos) { photo in
                let isSelected = model.selected.contains(photo.id)
                VStack(spacing: 4) {
                    Button { model.selected.formSymmetricDifference([photo.id]) } label: {
                        Color.clear.aspectRatio(1, contentMode: .fit)
                            .overlay { Image(decorative: photo.image, scale: 1).resizable().scaledToFill() }
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                            .contentShape(Rectangle())
                            .overlay(alignment: .topTrailing) {
                                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                    .font(.title3).foregroundStyle(.white, isSelected ? Color.accentColor : .clear)
                                    .shadow(radius: 2).padding(6)
                            }
                            .overlay(alignment: .bottomLeading) {
                                if let duration = photo.duration {
                                    Label(Self.length(duration), systemImage: "video.fill")
                                        .font(.caption2.monospacedDigit()).foregroundStyle(.white)
                                        .padding(.horizontal, 6).padding(.vertical, 3)
                                        .background(.black.opacity(0.55), in: Capsule()).padding(6)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(photo.duration.map { "影片 \(Self.length($0))" } ?? "照片")，\(photo.date.formatted(date: .omitted, time: .shortened))")
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    Menu {
                        ForEach(store.dogs) { other in
                            Button { model.toggle(other.id, on: photo.id, current: dog.id) } label: {
                                if photo.dogIDs.contains(other.id) { Label(other.name, systemImage: "checkmark") }
                                else { Text(other.name) }
                            }
                        }
                    } label: { Text(label(photo)).font(.caption).lineLimit(1) }
                }
            }
        }
    }

    private static func length(_ seconds: TimeInterval) -> String {
        Duration.seconds(seconds.rounded()).formatted(.time(pattern: .minuteSecond))
    }

    private func label(_ photo: ReviewPhoto) -> String {
        let names = store.dogs.filter { photo.dogIDs.contains($0.id) }.map(\.name).joined(separator: "、")
        if names.isEmpty { return "是誰？" }
        // Mark uncertainty only on this dog's photos, because isClear is calculated for this dog.
        return photo.dogIDs.contains(dog.id) && !photo.isClear && !photo.isConfirmed ? "\(names)？" : names
    }

    private func writeDraft() {
        let since = dog.lastUpdate ?? dog.stayStart
        draft = DraftWriter.draft(dog: dog, events: store.events(for: dog.id, since: since), language: language)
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
