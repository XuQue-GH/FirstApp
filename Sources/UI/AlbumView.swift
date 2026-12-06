import SwiftUI
import PhotosUI
import UIKit

// MARK: - 底部两个标签

struct AlbumRootView: View {
    @ObservedObject var vault: Vault
    let mode: VaultMode

    var body: some View {
        TabView {
            AlbumView(vault: vault, mode: mode)
                .tabItem { Label("相册", systemImage: "square.grid.2x2.fill") }
            SettingsView(vault: vault)
                .tabItem { Label("设置", systemImage: "gearshape.fill") }
        }
        .tint(Theme.blue)
        .preferredColorScheme(.dark)
    }
}

// MARK: - 相册

private struct ViewerTarget: Identifiable {
    let id = UUID()
    let index: Int
}

struct AlbumView: View {
    @ObservedObject var vault: Vault
    let mode: VaultMode

    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var importing = false
    @State private var progressText = ""
    @State private var viewerTarget: ViewerTarget?
    @State private var deleteTarget: VaultItem?
    @State private var showCamera = false
    @State private var showIntruders = false
    @ObservedObject private var intruders = IntruderStore.shared

    private let columns = [
        GridItem(.flexible(), spacing: 3),
        GridItem(.flexible(), spacing: 3),
        GridItem(.flexible(), spacing: 3)
    ]

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 8) {
                        if !intruders.items.isEmpty {
                            intruderEntry
                        }

                        LazyVGrid(columns: columns, spacing: 3) {
                            ForEach(vault.items) { item in
                                Button {
                                    if let idx = vault.items.firstIndex(of: item) {
                                        viewerTarget = ViewerTarget(index: idx)
                                    }
                                } label: {
                                    ThumbCell(vault: vault, item: item)
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button(role: .destructive) {
                                        deleteTarget = item
                                    } label: {
                                        Label("删除", systemImage: "trash")
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 3)
                    }
                    .padding(.bottom, 20)
                }

                if vault.items.isEmpty {
                    emptyState
                }

                if importing {
                    importOverlay
                }
            }
            .navigationTitle("私密相册")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        showCamera = true
                    } label: {
                        Image(systemName: "camera")
                            .font(.system(size: 19, weight: .regular))
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    PhotosPicker(selection: $pickerItems, maxSelectionCount: 0, matching: .images) {
                        Image(systemName: "plus")
                            .font(.system(size: 20, weight: .regular))
                    }
                    .disabled(importing)
                }
            }
            .fullScreenCover(isPresented: $showCamera) {
                CameraPickerView { data in
                    _ = vault.addPhoto(data: data)
                }
            }
            .sheet(isPresented: $showIntruders) {
                IntruderGridView()
            }
            .onChange(of: pickerItems) { newValue in
                guard !newValue.isEmpty else { return }
                let batch = newValue
                pickerItems = []
                Task { await importPhotos(batch) }
            }
            .fullScreenCover(item: $viewerTarget) { target in
                PhotoViewer(vault: vault, items: vault.items, startIndex: target.index) { item in
                    ThumbCache.shared.evict(item.id)
                    vault.delete(item)
                }
            }
            .confirmationDialog(
                "删除这张照片？",
                isPresented: Binding(
                    get: { deleteTarget != nil },
                    set: { if !$0 { deleteTarget = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("删除", role: .destructive) {
                    if let item = deleteTarget {
                        ThumbCache.shared.evict(item.id)
                        vault.delete(item)
                    }
                    deleteTarget = nil
                }
                Button("取消", role: .cancel) { deleteTarget = nil }
            }
        }
        .preferredColorScheme(.dark)
    }

    private var intruderEntry: some View {
        Button {
            showIntruders = true
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "eye.trianglebadge.exclamationmark")
                    .font(.system(size: 16))
                    .foregroundColor(.orange)
                Text("闯入者")
                    .font(.system(size: 16))
                    .foregroundColor(.white)
                Text("\(intruders.items.count) 张")
                    .font(.system(size: 14))
                    .foregroundColor(Theme.textDim)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(Theme.textDim)
            }
            .padding(.horizontal, 14)
            .frame(height: 50)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color(white: 0.09)))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 12)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 44, weight: .ultraLight))
                .foregroundColor(Color(white: 0.35))
            Text("还没有照片")
                .font(.system(size: 17))
                .foregroundColor(Color(white: 0.55))
            Text("点右上角 + 从系统相册导入")
                .font(.system(size: 14))
                .foregroundColor(Color(white: 0.35))
        }
        .offset(y: -30)
    }

    private var importOverlay: some View {
        ZStack {
            Color.black.opacity(0.75).ignoresSafeArea()
            VStack(spacing: 14) {
                ProgressView().tint(.white)
                Text(progressText.isEmpty ? "正在导入" : progressText)
                    .font(.system(size: 15))
                    .foregroundColor(.white)
            }
            .padding(28)
            .background(RoundedRectangle(cornerRadius: 16).fill(Color(white: 0.14)))
        }
    }

    @MainActor
    private func importPhotos(_ items: [PhotosPickerItem]) async {
        importing = true
        var failed = 0
        for (idx, item) in items.enumerated() {
            progressText = "正在导入 \(idx + 1)/\(items.count)"
            if let data = try? await item.loadTransferable(type: Data.self) {
                if vault.addPhoto(data: data) == nil { failed += 1 }
            } else {
                failed += 1
            }
        }
        progressText = ""
        importing = false
        if failed > 0 {
            progressText = "\(failed) 张未能导入"
        }
    }
}

// MARK: - 缩略图

struct ThumbCell: View {
    let vault: Vault
    let item: VaultItem
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Rectangle().fill(Color(white: 0.12))
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .clipped()
        .contentShape(Rectangle())
        .task(id: item.id) {
            if image == nil {
                image = await ThumbCache.shared.thumb(vault: vault, item: item)
            }
        }
    }
}

// MARK: - 大图

struct PhotoViewer: View {
    @ObservedObject var vault: Vault
    let items: [VaultItem]
    let startIndex: Int
    let onDelete: (VaultItem) -> Void

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var app: AppState
    @State private var index: Int
    @State private var showDeleteConfirm = false
    @State private var chromeVisible = true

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

            if chromeVisible {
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
            }

            // 大图是全屏盖在相册上的，切后台时也要盖住，别把照片留在快照里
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
