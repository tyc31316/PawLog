import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var sync: CloudSync
    @State private var syncing = false
    /// The dog on the edit screen; a new one while adding.
    @State private var editing: Dog?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(store.dogs.filter(\.isMine)) { dog in
                        Button { editing = dog } label: { OwnDogRow(dog: dog) }
                    }
                    Button("新增我的狗", systemImage: "plus") {
                        var dog = Dog()
                        dog.isMine = true
                        editing = dog
                    }
                } header: { Text("我的狗") } footer: {
                    Text("照片隨時都會認牠，不會當成客人的狗。整理照片時，有牠的照片會留著。")
                }
                Section {
                    NavigationLink { DogArchiveView() } label: {
                        Label("狗狗檔案庫", systemImage: "books.vertical").badge(ArchivedDog.all(store.dogs).count)
                    }
                } footer: {
                    Text("來過和即將來的客人狗狗，以及每次來的日期。")
                }
                if sync.isAvailable {
                    Section {
                        Button { syncing = true } label: {
                            LabeledContent {
                                if sync.problem != nil { Text("有問題").foregroundStyle(.orange) }
                                else { Text(sync.isOn ? "已開啟" : "未開啟").foregroundStyle(Color.secondary) }
                            } label: {
                                Label("同步", systemImage: sync.problem == nil ? "arrow.triangle.2.circlepath.icloud" : "exclamationmark.icloud")
                            }
                        }
                        .foregroundStyle(.primary)
                    }
                }
            }
            .navigationTitle("設定")
            .sheet(item: $editing) { DogEditView(dog: $0) }
            .sheet(isPresented: $syncing) { SyncView() }
        }
    }
}

private struct OwnDogRow: View {
    let dog: Dog

    var body: some View {
        HStack(spacing: 12) {
            DogAvatar(dog: dog, size: 48)
            VStack(alignment: .leading, spacing: 3) {
                Text(dog.name).font(.headline).foregroundStyle(Color.primary)
                if dog.referenceFiles.isEmpty {
                    Text("還沒有參考照片").font(.footnote).foregroundStyle(.orange)
                } else {
                    Text("\(dog.referenceFiles.count) 張參考照片").font(.subheadline).foregroundStyle(Color.secondary)
                }
            }
        }
    }
}
