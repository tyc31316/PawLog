import Photos
import SwiftUI
import UIKit

@MainActor
final class CleanupModel: ObservableObject {
    enum Phase: Equatable { case scanning(Int, Int), ready, failed(String) }
    @Published var phase = Phase.scanning(0, 0)
    @Published var photos: [CleanupPhoto] = []
    @Published var selected: Set<String> = []
    @Published var warnings: [String] = []
    /// Set to show what was examined so far.
    var stopEarly = false

    func scan(store: Store) async {
        let status = await PhotoLibrary.requestAccess()
        guard status == .authorized || status == .limited else {
            phase = .failed("沒有照片權限。請到「設定」裡的「歐拉要上班」開啟照片存取。")
            return
        }
        if status == .limited { warnings.append("目前只能看到你允許的部分照片。") }
        if !PhotoMatcher.canCompare { warnings.append("模擬器無法自動認狗，請手動標記；在 iPhone 上會自動比對。") }

        let dogs = store.dogs, now = Date.now
        let collected = PhotoLibrary.toDeleteIDs()
        func candidates(_ asset: PHAsset) -> Set<UUID> {
            let date = asset.creationDate ?? now
            // If two stays of one dog overlap, the one still waiting for an update decides.
            return Set(Dog.onePerEntry(dogs.filter { $0.mayAppear(at: date) }, at: date) { CleanupRules.isDone($0, with: date, now: now) ? 0 : 1 }.map(\.id))
        }
        let assets = PhotoLibrary.cleanupCandidates().filter {
            !collected.contains($0.localIdentifier) && CleanupRules.isRelevant(
                date: $0.creationDate ?? now, possible: store.confirmed[$0.localIdentifier] ?? candidates($0), dogs: dogs, now: now)
        }

        let matcher = PhotoMatcher()
        do {
            let missing = try await matcher.loadReferences(Dictionary(uniqueKeysWithValues: dogs.map {
                ($0.id, $0.referenceFiles.map(store.referenceURL))
            }))
            let names = dogs.filter { $0.isMine && missing.contains($0.id) }.map(\.name)
            if !names.isEmpty { warnings.append("\(names.joined(separator: "、"))沒有參考照片，認不出牠，牠的照片可能被當成別的狗。") }
        } catch {
            phase = .failed("無法分析參考照片：\(error.localizedDescription)")
            return
        }

        var failures = 0
        for (index, asset) in assets.enumerated() {
            if Task.isCancelled { return }
            if stopEarly {
                warnings.append("還有 \(assets.count - index) 個沒看過，下次打開會接著看。")
                break
            }
            phase = .scanning(index + 1, assets.count)
            let id = asset.localIdentifier, known = store.confirmed[id]
            do {
                guard let (found, _) = try await matcher.examine(asset) else { failures += 1; continue }
                guard found.dogCount > 0 || known != nil else { continue }
                let suggestions = await matcher.identify(found, candidates: candidates(asset))
                photos.append(CleanupPhoto(
                    id: id, date: asset.creationDate ?? now, duration: asset.mediaType == .video ? asset.duration : nil,
                    cover: found.cover, isFavorite: asset.isFavorite, dogCount: found.dogCount, suggestions: suggestions,
                    tags: CleanupRules.tags(confirmed: known, suggestions: suggestions, dogCount: found.dogCount, dogs: dogs),
                    isConfirmed: known != nil))
            } catch { failures += 1 }
        }
        if Task.isCancelled { return }
        if failures > 0 { warnings.append("有 \(failures) 個照片或影片無法讀取或分析。") }
        await matcher.pruneCache(references: Set(dogs.flatMap(\.referenceFiles)))

        selected = Set(photos.filter {
            !$0.isFavorite && !store.kept.contains($0.id) && CleanupRules.group($0, dogs: store.dogs, now: .now) == .ready
        }.map(\.id))
        phase = .ready
    }

    func toggle(_ dogID: UUID, on photoID: String, store: Store) {
        guard let i = photos.firstIndex(where: { $0.id == photoID }) else { return }
        photos[i].tags.formSymmetricDifference([dogID])
        photos[i].isHandTagged = true
        store.setTags(photos[i].tags, on: photoID)
        if CleanupRules.group(photos[i], dogs: store.dogs, now: .now) != .ready { selected.remove(photoID) }
    }

    /// Puts the selected photos in the album. Ready photos left unselected are remembered, so they are not preselected again.
    /// Returns how many were moved.
    func collect(store: Store) async throws -> Int {
        let groups = Dictionary(uniqueKeysWithValues: photos.map { ($0.id, CleanupRules.group($0, dogs: store.dogs, now: .now)) })
        // A dog's update may have been undone meanwhile.
        let moving = selected.filter { groups[$0]?.canCollect ?? false }
        try await PhotoLibrary.addToDeleteAlbum(Array(moving))
        store.setKept(Set(groups.filter { $0.value == .ready && !moving.contains($0.key) }.keys), notKept: moving)
        photos.removeAll { moving.contains($0.id) }
        selected = []
        return moving.count
    }
}

/// Collects photos of dogs that were already updated into the to-delete album. Never deletes anything itself.
struct CleanupView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = CleanupModel()
    @State private var working = false
    @State private var moved: Int?
    @State private var problem: String?
    /// The video being previewed.
    @State private var previewing: PreviewedVideo?

    var body: some View {
        NavigationStack {
            Group {
                switch model.phase {
                case .scanning(let done, let total):
                    VStack(spacing: 20) {
                        ProgressView(total == 0 ? "正在準備" : "正在看照片和影片 \(done)/\(total)",
                                     value: Double(done), total: Double(max(total, 1)))
                        if total > 0 {
                            Text("看過的會記住，下次不用重看。").font(.footnote).foregroundStyle(.secondary)
                            Button("先整理看過的") { model.stopEarly = true }.buttonStyle(.bordered)
                        }
                    }
                    .padding(40)
                case .failed(let message):
                    ContentUnavailableView("無法整理照片", systemImage: "photo.badge.exclamationmark", description: Text(message))
                case .ready:
                    content
                }
            }
            .navigationTitle("整理照片")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("關閉") { dismiss() } } }
        }
        .alert("沒能放進相簿", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("好") {}
        } message: { Text(problem ?? "") }
        .videoPreview($previewing) { id in
            // Looked up each time, so the name changes along with the tags.
            if let photo = model.photos.first(where: { $0.id == id }) { tagMenu(photo) }
        }
        .task { await model.scan(store: store) }
    }

    private var content: some View {
        let groups = Dictionary(grouping: model.photos) { photo in
            switch CleanupRules.group(photo, dogs: store.dogs, now: .now) {
            case .ready: 0
            case .unsure: 1
            case .waiting: 2
            case .own: 3
            }
        }
        let ready = groups[0] ?? [], unsure = groups[1] ?? [], waiting = groups[2] ?? []
        // Photos with your own dog are always kept, so they are not shown.
        let isEmpty = ready.isEmpty && unsure.isEmpty && waiting.isEmpty
        return ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                ForEach(model.warnings, id: \.self) {
                    Label($0, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.orange)
                }
                if let moved {
                    Label("已把 \(moved) 個放進「\(PhotoLibrary.toDeleteAlbumName)」相簿。要刪除時，到「照片」打開相簿、全選，再選「刪除」，不是「從相簿中移除」。",
                          systemImage: "checkmark.circle").font(.footnote)
                }
                if isEmpty {
                    ContentUnavailableView("沒有要整理的照片", systemImage: "checkmark.circle",
                                           description: Text("只看最近 \(PhotoLibrary.cleanupDays) 天、寄養期間拍的照片和影片。更新狗狗之後，牠的照片會出現在這裡。"))
                }
                if !ready.isEmpty {
                    section("可以整理", ready, note: "你拍照後都傳過這些狗的更新了，或寄養已經結束。喜好項目和你上次留下的不會自動勾選。", selectable: true)
                }
                if !unsure.isEmpty {
                    section("需要確認", unsure, note: "不確定是誰，或照片裡還有沒標到的狗。全選不包含沒有名字的照片。", selectable: true)
                }
                if !waiting.isEmpty {
                    section("還在等", waiting, note: "照片裡還有狗在等你傳更新，傳了之後才能整理。對方傳的不算。", selectable: false)
                }
            }
            .padding()
        }
        .safeAreaInset(edge: .bottom) {
            if !isEmpty {
                Button { Task { await collect() } } label: {
                    Text("把 \(model.selected.count) 個放進「\(PhotoLibrary.toDeleteAlbumName)」").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(working || model.selected.isEmpty)
                .padding().background(.bar)
            }
        }
    }

    private func section(_ title: String, _ photos: [CleanupPhoto], note: String, selectable: Bool) -> some View {
        let named = Set(photos.filter { photo in store.dogs.contains { photo.tags.contains($0.id) } }.map(\.id))
        let allSelected = named.isSubset(of: model.selected)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("\(title)（\(photos.count)）").font(.headline)
                Spacer()
                if selectable, !named.isEmpty {
                    Button(allSelected ? "取消全選" : "全選") {
                        if allSelected { model.selected.subtract(named) } else { model.selected.formUnion(named) }
                    }
                }
            }
            Text(note).font(.footnote).foregroundStyle(.secondary)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 105), spacing: 10)], spacing: 14) {
                ForEach(photos) { photo in
                    VStack(spacing: 4) {
                        LibraryTile(photo: photo, isSelected: selectable ? model.selected.contains(photo.id) : nil) {
                            model.selected.formSymmetricDifference([photo.id])
                        }
                        .overlay {
                            if photo.duration != nil {
                                VideoPlayButton(date: photo.date) { previewing = PreviewedVideo(id: photo.id, date: photo.date) }.disabled(working)
                            }
                        }
                        tagMenu(photo).font(.caption)
                    }
                }
            }
        }
    }

    /// Lists your own dog too: tagging it on a photo taken for a guest's keeps the photo and takes it off this screen.
    private func tagMenu(_ photo: CleanupPhoto) -> some View {
        Menu {
            ForEach(Dog.onePerEntry(store.dogs, at: photo.date) { photo.tags.contains($0.id) ? 1 : 0 }) { dog in
                Button { model.toggle(dog.id, on: photo.id, store: store) } label: {
                    if photo.tags.contains(dog.id) { Label(dog.name, systemImage: "checkmark") }
                    else { Text(dog.name) }
                }
            }
        } label: { Text(label(photo)).lineLimit(1) }
    }

    private func label(_ photo: CleanupPhoto) -> String {
        func names(_ ids: Set<UUID>) -> String { store.dogs.filter { ids.contains($0.id) }.map(\.name).joined(separator: "、") }
        let tagged = names(photo.tags)
        switch CleanupRules.group(photo, dogs: store.dogs, now: .now) {
        case .ready: return tagged
        case .unsure: return tagged.isEmpty ? "是誰？" : "\(tagged)？"
        case .waiting(let dogs): return "等 \(names(dogs))"
        case .own: return tagged
        }
    }

    private func collect() async {
        working = true
        defer { working = false }
        do { moved = try await model.collect(store: store) }
        catch { problem = error.localizedDescription }
    }
}

/// Loads its small image only when it scrolls into view, because there can be hundreds.
private struct LibraryTile: View {
    let photo: CleanupPhoto
    let isSelected: Bool?
    let action: () -> Void
    @State private var image: CGImage?

    var body: some View {
        PhotoTile(image: image, date: photo.date, duration: photo.duration, isSelected: isSelected,
                  isFavorite: photo.isFavorite, action: action)
            .task {
                guard image == nil else { return }
                // The library's own thumbnail of a video is its first frame, which may not show a dog.
                if let cover = photo.cover.flatMap({ ImageTools.decode($0, maxSide: 400) }) { image = cover }
                else { image = await Self.thumbnail(photo.id) }
            }
    }

    private static func thumbnail(_ id: String) async -> CGImage? {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else { return nil }
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        // Calls back exactly once, unlike the default mode.
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        let image: UIImage? = await withCheckedContinuation { continuation in
            PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 400, height: 400),
                                                  contentMode: .aspectFill, options: options) { image, _ in
                continuation.resume(returning: image)
            }
        }
        // Drawing applies the photo's orientation, which cgImage alone leaves out.
        return image?.preparingThumbnail(of: image?.size ?? .zero)?.cgImage ?? image?.cgImage
    }
}
