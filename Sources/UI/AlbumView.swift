import SwiftUI
import PhotosUI
import UIKit

// MARK: - 底部两个标签

struct AlbumRootView: View {
    @ObservedObject var vault: Vault
    let mode: VaultMode

    var body: some View {
        TabView {
            AlbumListView(vault: vault)
                .tabItem { Label("相册", systemImage: "square.grid.2x2.fill") }
            SettingsView(vault: vault)
                .tabItem { Label("设置", systemImage: "gearshape.fill") }
        }
        .tint(Theme.blue)
        .preferredColorScheme(.dark)
    }
}

// MARK: - 相册排序

enum AlbumSort: String, CaseIterable {
    case recent = "最近添加"
    case name = "名称"
    case count = "照片数量"
}

// MARK: - 相册列表

struct AlbumListView: View {
    @ObservedObject var vault: Vault
    @ObservedObject private var intruders = IntruderStore.shared

    @State private var sort: AlbumSort = .recent
    @State private var deletingAlbum: Album?
    @State private var showTrash = false
    @State private var showIntruders = false
    @State private var prompt: AlbumPrompt?
    @State private var promptText = ""

    private let columns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12)
    ]

    private var sortedAlbums: [Album] {
        switch sort {
        case .recent:
            return vault.albums.sorted { $0.createdAt > $1.createdAt }
        case .name:
            return vault.albums.sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
        case .count:
            return vault.albums.sorted { vault.count(in: $0.id) > vault.count(in: $1.id) }
        }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 12) {
                        if !intruders.items.isEmpty {
                            intruderEntry
                        }

                        LazyVGrid(columns: columns, spacing: 18) {
                            ForEach(sortedAlbums) { album in
                                NavigationLink {
                                    AlbumDetailView(vault: vault, albumId: album.id)
                                } label: {
                                    AlbumCard(vault: vault, album: album)
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button {
                                        promptText = album.name
                                        prompt = .rename(album)
                                    } label: {
                                        Label("重命名", systemImage: "pencil")
                                    }
                                    if album.id != Vault.defaultAlbumId {
                                        Button(role: .destructive) {
                                            deletingAlbum = album
                                        } label: {
                                            Label("删除相册", systemImage: "trash")
                                        }
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 16)

                        Button {
                            showTrash = true
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "trash")
                                    .font(.system(size: 16))
                                Text("回收站")
                                    .font(.system(size: 16))
                                Spacer()
                                Text("\(vault.trashedItems.count) 张")
                                    .font(.system(size: 14))
                                    .foregroundColor(Theme.textDim)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundColor(Theme.textDim)
                            }
                            .padding(.horizontal, 14)
                            .frame(height: 50)
                            .background(RoundedRectangle(cornerRadius: 12).fill(Color(white: 0.09)))
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 20)
                    }
                }
            }
            .navigationTitle("私密相册")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Menu {
                        Picker("排序", selection: $sort) {
                            ForEach(AlbumSort.allCases, id: \.self) { mode in
                                Text(mode.rawValue).tag(mode)
                            }
                        }
                    } label: {
                        Image(systemName: "arrow.up.arrow.down")
                            .font(.system(size: 17))
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        promptText = ""
                        prompt = .create
                    } label: {
                        Image(systemName: "folder.badge.plus")
                            .font(.system(size: 19))
                    }
                }
            }
            .sheet(isPresented: $showTrash) {
                TrashView(vault: vault)
            }
            .sheet(isPresented: $showIntruders) {
                IntruderGridView()
            }
            .alert(prompt?.title ?? "", isPresented: Binding(
                get: { prompt != nil },
                set: { if !$0 { prompt = nil } }
            )) {
                TextField("相册名", text: $promptText)
                Button("确定") { commitPrompt() }
                Button("取消", role: .cancel) { prompt = nil }
            }
            .confirmationDialog("删除这个相册？", isPresented: Binding(
                get: { deletingAlbum != nil },
                set: { if !$0 { deletingAlbum = nil } }
            ), titleVisibility: .visible) {
                Button("删除", role: .destructive) {
                    if let album = deletingAlbum { vault.deleteAlbum(album) }
                    deletingAlbum = nil
                }
                Button("取消", role: .cancel) { deletingAlbum = nil }
            } message: {
                Text("相册里的照片会进回收站，30 天后才真正删除。")
            }
        }
    }

    private func commitPrompt() {
        let name = promptText.trimmingCharacters(in: .whitespacesAndNewlines)
        if let current = prompt, !name.isEmpty {
            switch current {
            case .create:
                vault.addAlbum(name: name)
            case .rename(let album):
                vault.rename(album, to: name)
            }
        }
        prompt = nil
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
        .padding(.horizontal, 16)
    }
}

enum AlbumPrompt: Identifiable {
    case create
    case rename(Album)

    var id: String {
        switch self {
        case .create: return "create"
        case .rename(let album): return album.id
        }
    }

    var title: String {
        switch self {
        case .create: return "新建相册"
        case .rename: return "重命名"
        }
    }
}

// MARK: - 相册卡片

struct AlbumCard: View {
    @ObservedObject var vault: Vault
    let album: Album
    @State private var cover: UIImage?

    private var count: Int { vault.count(in: album.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 14).fill(Color(white: 0.10))
                if let cover {
                    Image(uiImage: cover)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.system(size: 30, weight: .ultraLight))
                        .foregroundColor(Color(white: 0.32))
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 14))

            Text(album.name)
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(.white)
                .lineLimit(1)
            Text("\(count) 张")
                .font(.system(size: 12))
                .foregroundColor(Theme.textDim)
        }
        .task(id: album.coverItemId ?? "auto-\(count)") {
            cover = nil
            guard let item = vault.coverItem(for: album) else { return }
            cover = await ThumbCache.shared.thumb(vault: vault, item: item)
        }
    }
}

// MARK: - 相册详情

struct AlbumDetailView: View {
    @ObservedObject var vault: Vault
    let albumId: String

    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var importing = false
    @State private var progressText = ""
    @State private var viewerTarget: ViewerTarget?
    @State private var selecting = false
    @State private var selected = Set<String>()
    @State private var showCamera = false
    @State private var showMove = false
    @State private var confirmDelete = false

    private let columns = [
        GridItem(.flexible(), spacing: 3),
        GridItem(.flexible(), spacing: 3),
        GridItem(.flexible(), spacing: 3)
    ]

    private var album: Album? { vault.album(albumId) }
    private var photos: [VaultItem] { vault.items(in: albumId) }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            ScrollView {
                LazyVGrid(columns: columns, spacing: 3) {
                    ForEach(photos) { item in
                        Button {
                            if selecting {
                                toggle(item)
                            } else if let idx = photos.firstIndex(of: item) {
                                viewerTarget = ViewerTarget(index: idx)
                            }
                        } label: {
                            ThumbCell(vault: vault, item: item)
                                .overlay(alignment: .topTrailing) {
                                    if selecting {
                                        Image(systemName: selected.contains(item.id) ? "checkmark.circle.fill" : "circle")
                                            .font(.system(size: 20))
                                            .foregroundColor(selected.contains(item.id) ? Theme.blue : .white)
                                            .padding(6)
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button {
                                if let album { vault.setCover(item, for: album) }
                            } label: {
                                Label("设为封面", systemImage: "rectangle.on.rectangle")
                            }
                            Button(role: .destructive) {
                                vault.trash([item])
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                    }
                }
                .padding(.horizontal, 3)
                .padding(.bottom, 90)
            }

            if photos.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.system(size: 44, weight: .ultraLight))
                        .foregroundColor(Color(white: 0.35))
                    Text("这个相册还没有照片")
                        .font(.system(size: 16))
                        .foregroundColor(Color(white: 0.55))
                    Text("点右上角 + 导入，或直接拍一张")
                        .font(.system(size: 13))
                        .foregroundColor(Color(white: 0.35))
                }
                .offset(y: -20)
            }

            if importing {
                importOverlay
            }

            if selecting {
                VStack {
                    Spacer()
                    selectionBar
                }
            }
        }
        .navigationTitle(album?.name ?? "相册")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                if selecting {
                    Button("取消") {
                        selecting = false
                        selected.removeAll()
                    }
                } else {
                    Menu {
                        Button {
                            showCamera = true
                        } label: {
                            Label("拍照", systemImage: "camera")
                        }
                        Button {
                            selecting = true
                        } label: {
                            Label("选择照片", systemImage: "checkmark.circle")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.system(size: 19))
                    }
                }
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                PhotosPicker(selection: $pickerItems, maxSelectionCount: 0, matching: .images) {
                    Image(systemName: "plus")
                        .font(.system(size: 20))
                }
                .disabled(importing)
            }
        }
        .onChange(of: pickerItems) { newValue in
            guard !newValue.isEmpty else { return }
            let batch = newValue
            pickerItems = []
            Task { await importPhotos(batch) }
        }
        .fullScreenCover(isPresented: $showCamera) {
            CameraPickerView { data in
                _ = vault.addPhoto(data: data, albumId: albumId)
            }
        }
        .fullScreenCover(item: $viewerTarget) { target in
            PhotoViewer(vault: vault, items: photos, startIndex: target.index) { item in
                vault.trash([item])
            }
        }
        .sheet(isPresented: $showMove) {
            MoveToAlbumSheet(vault: vault) { targetAlbumId in
                let moving = photos.filter { selected.contains($0.id) }
                vault.move(moving, to: targetAlbumId)
                selected.removeAll()
                selecting = false
            }
        }
        .confirmationDialog("删除选中的 \(selected.count) 张？", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                let list = photos.filter { selected.contains($0.id) }
                vault.trash(list)
                selected.removeAll()
                selecting = false
            }
            Button("取消", role: .cancel) { }
        } message: {
            Text("会先放进回收站，30 天后才真正删除。")
        }
    }

    private var selectionBar: some View {
        HStack(spacing: 14) {
            Text("已选 \(selected.count) 张")
                .font(.system(size: 14))
                .foregroundColor(.white)
            Spacer()
            Button {
                showMove = true
            } label: {
                Label("移动", systemImage: "folder")
                    .font(.system(size: 14))
            }
            .disabled(selected.isEmpty)
            Button {
                confirmDelete = true
            } label: {
                Label("删除", systemImage: "trash")
                    .font(.system(size: 14))
                    .foregroundColor(.red)
            }
            .disabled(selected.isEmpty)
        }
        .padding(.horizontal, 18)
        .frame(height: 54)
        .background(.ultraThinMaterial)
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

    private func toggle(_ item: VaultItem) {
        if selected.contains(item.id) {
            selected.remove(item.id)
        } else {
            selected.insert(item.id)
        }
    }

    @MainActor
    private func importPhotos(_ items: [PhotosPickerItem]) async {
        importing = true
        var failed = 0
        for (idx, item) in items.enumerated() {
            progressText = "正在导入 \(idx + 1)/\(items.count)"
            if let data = try? await item.loadTransferable(type: Data.self) {
                if vault.addPhoto(data: data, albumId: albumId) == nil { failed += 1 }
            } else {
                failed += 1
            }
        }
        progressText = ""
        importing = false
        if failed > 0 { progressText = "\(failed) 张未能导入" }
    }
}

// MARK: - 移动到相册

struct MoveToAlbumSheet: View {
    @ObservedObject var vault: Vault
    let onPick: (String) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(vault.albums) { album in
                    Button {
                        onPick(album.id)
                        dismiss()
                    } label: {
                        HStack {
                            Text(album.name).foregroundColor(.white)
                            Spacer()
                            Text("\(vault.count(in: album.id)) 张")
                                .foregroundColor(Theme.textDim)
                        }
                    }
                    .listRowBackground(Color(white: 0.07))
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("移动到")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

// MARK: - 回收站

struct TrashView: View {
    @ObservedObject var vault: Vault
    @Environment(\.dismiss) private var dismiss

    @State private var confirmEmpty = false

    private let columns = [
        GridItem(.flexible(), spacing: 3),
        GridItem(.flexible(), spacing: 3),
        GridItem(.flexible(), spacing: 3)
    ]

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                if vault.trashedItems.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "trash")
                            .font(.system(size: 38, weight: .ultraLight))
                            .foregroundColor(Color(white: 0.35))
                        Text("回收站是空的")
                            .font(.system(size: 16))
                            .foregroundColor(Theme.textDim)
                    }
                } else {
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 3) {
                            ForEach(vault.trashedItems) { item in
                                ThumbCell(vault: vault, item: item)
                                    .contextMenu {
                                        Button {
                                            vault.restore([item])
                                        } label: {
                                            Label("恢复", systemImage: "arrow.uturn.backward")
                                        }
                                        Button(role: .destructive) {
                                            vault.deleteForever([item])
                                        } label: {
                                            Label("彻底删除", systemImage: "trash.slash")
                                        }
                                    }
                            }
                        }
                        .padding(.horizontal, 3)
                        .padding(.bottom, 20)
                    }
                }
            }
            .navigationTitle("回收站")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("清空") { confirmEmpty = true }
                        .disabled(vault.trashedItems.isEmpty)
                }
            }
            .confirmationDialog("彻底清空回收站？", isPresented: $confirmEmpty, titleVisibility: .visible) {
                Button("清空", role: .destructive) { vault.emptyTrash() }
                Button("取消", role: .cancel) { }
            } message: {
                Text("清空后无法恢复。")
            }
        }
        .preferredColorScheme(.dark)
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
