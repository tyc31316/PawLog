import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var store: Store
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
            }
            .navigationTitle("設定")
            .sheet(item: $editing) { DogEditView(dog: $0) }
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
