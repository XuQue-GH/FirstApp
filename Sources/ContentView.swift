import SwiftUI

struct ContentView: View {
    @StateObject private var store = TodoStore()
    @State private var draft = ""

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    TextField("要做点什么…", text: $draft)
                        .textFieldStyle(.roundedBorder)
                        .submitLabel(.done)
                        .onSubmit(addItem)
                    Button("添加", action: addItem)
                        .buttonStyle(.borderedProminent)
                }
                .padding(.horizontal)
                .padding(.vertical, 10)

                List {
                    ForEach(store.items) { item in
                        Button {
                            store.toggle(item)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: item.done ? "checkmark.circle.fill" : "circle")
                                    .font(.title3)
                                    .foregroundStyle(item.done ? Color.green : Color.secondary)
                                Text(item.title)
                                    .strikethrough(item.done)
                                    .foregroundStyle(item.done ? Color.secondary : Color.primary)
                                Spacer()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .onDelete(perform: store.remove)
                }
                .listStyle(.plain)
                .overlay {
                    if store.items.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "checklist")
                                .font(.system(size: 44))
                                .foregroundStyle(.tertiary)
                            Text("还没有待办")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("待办清单")
        }
    }

    private func addItem() {
        store.add(draft)
        draft = ""
    }
}
