import SwiftUI
import AVKit

// MARK: - 大图

struct ViewerTarget: Identifiable {
    let id = UUID()
    let index: Int
}

struct PhotoViewer: View {
    @ObservedObject var vault: Vault
    let items: [VaultItem]
    let startIndex: Int
    let onDelete: (VaultItem) -> Void

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var app: AppState
    @State private var index: Int
    @State private var showDeleteConfirm = false

    init(vault: Vault, items: [VaultItem], startIndex: Int, onDelete: @escaping (VaultItem) -> Void) {
        self.vault = vault
        self.items = items
        self.startIndex = startIndex
        self.onDelete = onDelete
        _index = State(initialValue: startIndex)
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            TabView(selection: $index) {
                ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                    PhotoPage(vault: vault, item: item)
                        .tag(idx)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .ignoresSafeArea()

            VStack {
                HStack(spacing: 18) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundColor(.white)
                            .frame(width: 38, height: 38)
                            .background(Circle().fill(Color.black.opacity(0.45)))
                    }
                    Spacer()
                    Text("\(min(index + 1, items.count)) / \(items.count)")
                        .font(.system(size: 14))
                        .foregroundColor(.white.opacity(0.8))
                    Spacer()
                    Button {
                        showDeleteConfirm = true
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(.white)
                            .frame(width: 38, height: 38)
                            .background(Circle().fill(Color.black.opacity(0.45)))
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 6)

                Spacer()
            }

            if app.obscured {
                Color.black.ignoresSafeArea()
            }
        }
        .preferredColorScheme(.dark)
        .confirmationDialog("删除这张照片？", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                guard index < items.count else { return }
                onDelete(items[index])
                dismiss()
            }
            Button("取消", role: .cancel) { }
        } message: {
            Text("会先放进回收站。")
        }
    }
}

struct PhotoPage: View {
    let vault: Vault
    let item: VaultItem
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Color.black
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                ProgressView().tint(.white)
            }
        }
        .task(id: item.id) {
            let loaded = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                vault.displayImage(for: item)
            }.value
            image = loaded
        }
    }
}
