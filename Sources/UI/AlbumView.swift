import SwiftUI
import PhotosUI
import Photos
import UIKit
import UniformTypeIdentifiers
import CoreTransferable

// MARK: - 底部两个标签

struct AlbumRootView: View {
    @ObservedObject var vault: Vault
    let mode: VaultMode
    @StateObject private var viewer = PhotoViewerCoordinator()
    @State private var tab = 0

    var body: some View {
        ZStack {
            ZStack {
                AlbumListView(vault: vault)
                    .opacity(tab == 0 ? 1 : 0)
                    .zIndex(tab == 0 ? 1 : 0)

                SettingsView(vault: vault)
                    .opacity(tab == 1 ? 1 : 0)
                    .zIndex(tab == 1 ? 1 : 0)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                LiquidTabBar(selection: $tab)
            }

            if viewer.isPresented {
                PhotoZoomOverlay(coordinator: viewer)
                    .zIndex(50)
            }
        }
        .environmentObject(viewer)
    }
}

// MARK: - 相册排序

enum AlbumSort: String, CaseIterable {
    case recent = "最近添加"
    case name = "名称"
    case count = "数量"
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
    @State private var showBackup = false
    @State private var coverAlbum: Album?
    @State private var actionAlbum: Album?
    @State private var exportingAlbum: Album?
    @State private var exportMessage: String?

    private let columns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12)
    ]

    private var sortedAlbums: [Album] {
        let pinned = vault.albums
            .filter { $0.pinnedAt != nil }
            .sorted { ($0.pinnedAt ?? .distantPast) > ($1.pinnedAt ?? .distantPast) }
        let rest: [Album]
        switch sort {
        case .recent:
            rest = vault.albums
                .filter { $0.pinnedAt == nil }
                .sorted { $0.createdAt > $1.createdAt }
        case .name:
            rest = vault.albums
                .filter { $0.pinnedAt == nil }
                .sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
        case .count:
            let countMap = Dictionary(uniqueKeysWithValues:
                vault.albums.map { ($0.id, vault.count(in: $0.id)) })
            rest = vault.albums
                .filter { $0.pinnedAt == nil }
                .sorted {
                    let a = countMap[$0.id] ?? 0
                    let b = countMap[$1.id] ?? 0
                    if a == b { return $0.createdAt > $1.createdAt }
                    return a > b
                }
        }
        return pinned + rest
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color(.systemBackground).ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 12) {
                        if vault.liveItems.count > 0 && BackupState.needsReminder(for: vault.mode) {
                            backupHint
                        }
                        if !intruders.items.isEmpty {
                            intruderEntry
                        }

                        LazyVGrid(columns: columns, spacing: 16) {
                            ForEach(sortedAlbums) { album in
                                ZStack(alignment: .bottomTrailing) {
                                    NavigationLink {
                                        AlbumDetailView(vault: vault, albumId: album.id)
                                    } label: {
                                        AlbumCard(vault: vault, album: album)
                                    }
                                    .buttonStyle(PressScaleStyle(scale: 0.98, dim: 0, corner: 16))
                                    .contextMenu {
                                        albumMenu(album)
                                    }

                                    Button {
                                        Haptics.selection()
                                        actionAlbum = album
                                    } label: {
                                        Image(systemName: "ellipsis")
                                            .font(.system(size: 15, weight: .bold))
                                            .foregroundColor(.white)
                                            .rotationEffect(.degrees(90))
                                            .frame(width: 44, height: 44)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("更多操作")
                                    .padding(.trailing, 0)
                                    .padding(.bottom, 1)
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
                                    .foregroundColor(.secondary)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundColor(.secondary)
                            }
                            .padding(.horizontal, 14)
                            .frame(height: 50)
                            .background(RoundedRectangle(cornerRadius: 12).fill(Color(.secondarySystemBackground)))
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 20)
                    }
                }

                if let album = exportingAlbum {
                    ZStack {
                        Color.black.opacity(0.42).ignoresSafeArea()
                        VStack(spacing: 10) {
                            ProgressView().tint(.white)
                            Text("正在导出「\(album.name)」")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundColor(.white)
                            Text("按原始画质写回系统相册，照片多时要等一会儿")
                                .font(.system(size: 12))
                                .foregroundColor(.white.opacity(0.62))
                        }
                        .padding(.horizontal, 26)
                        .padding(.vertical, 22)
                        .background(RoundedRectangle(cornerRadius: 16).fill(Color.black.opacity(0.72)))
                    }
                    .zIndex(30)
                }

                if let message = exportMessage {
                    NoticeCard(title: "导出结果", message: message, onClose: {
                        exportMessage = nil
                    })
                    .zIndex(40)
                }
            }
            .navigationTitle("私密相册")
            .navigationBarTitleDisplayMode(.large)
            .sheet(isPresented: $showBackup) {
                ExportPackageView(vault: vault)
            }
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
            .sheet(item: $coverAlbum) { album in
                CoverPickerSheet(vault: vault, album: album)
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
            .confirmationDialog(actionAlbum?.name ?? "相册", isPresented: Binding(
                get: { actionAlbum != nil },
                set: { if !$0 { actionAlbum = nil } }
            ), titleVisibility: .visible) {
                if let album = actionAlbum {
                    Button("改封面") {
                        actionAlbum = nil
                        presentCover(album)
                    }
                    Button("重命名") {
                        actionAlbum = nil
                        presentRename(album)
                    }
                    Button(album.pinnedAt == nil ? "置顶" : "取消置顶") {
                        actionAlbum = nil
                        withAnimation(.easeInOut(duration: 0.22)) {
                            vault.setPinned(album, album.pinnedAt == nil)
                        }
                    }
                    Button("导出整册到系统相册") {
                        actionAlbum = nil
                        startExport(album)
                    }
                    if album.id != Vault.defaultAlbumId {
                        Button("删除相册", role: .destructive) {
                            actionAlbum = nil
                            presentDelete(album)
                        }
                    }
                }
                Button("取消", role: .cancel) { actionAlbum = nil }
            } message: {
                if let album = actionAlbum {
                    let counts = vault.counts(in: album.id)
                    Text("\(counts.photos) 张照片 · \(counts.videos) 个视频")
                }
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
                Text("相册里的照片会进回收站，" + TrashRetention.deleteHint)
            }
        }
    }

    @ViewBuilder
    private func albumMenu(_ album: Album) -> some View {
        Button {
            presentCover(album)
        } label: {
            Label("改封面", systemImage: "rectangle.on.rectangle")
        }
        Button {
            presentRename(album)
        } label: {
            Label("重命名", systemImage: "pencil")
        }
        Button {
            withAnimation(.easeInOut(duration: 0.22)) {
                vault.setPinned(album, album.pinnedAt == nil)
            }
        } label: {
            Label(album.pinnedAt == nil ? "置顶" : "取消置顶",
                  systemImage: album.pinnedAt == nil ? "pin" : "pin.slash")
        }
        Button {
            startExport(album)
        } label: {
            Label("导出整册", systemImage: "square.and.arrow.up")
        }
        if album.id != Vault.defaultAlbumId {
            Button(role: .destructive) {
                presentDelete(album)
            } label: {
                Label("删除相册", systemImage: "trash")
            }
        }
    }

    private func presentCover(_ album: Album) {
        afterDialog { coverAlbum = album }
    }

    private func presentRename(_ album: Album) {
        afterDialog {
            promptText = album.name
            prompt = .rename(album)
        }
    }

    private func presentDelete(_ album: Album) {
        afterDialog { deletingAlbum = album }
    }

    /// 关闭当前弹层后再开下一个，iOS 16 上连续 present 会被吞
    private func afterDialog(_ work: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    private func startExport(_ album: Album) {
        guard exportingAlbum == nil else { return }
        let items = vault.items(in: album.id)
        guard !items.isEmpty else {
            exportMessage = "「\(album.name)」是空的，没有可导出的内容"
            return
        }
        exportingAlbum = album
        Task {
            let outcome = await PhotoExporter.save(items: items, vault: vault)
            await MainActor.run {
                exportingAlbum = nil
                exportMessage = PhotoExporter.message(outcome)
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

    private var backupHint: some View {
        Button {
            showBackup = true
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "externaldrive.badge.exclamationmark")
                    .font(.system(size: 15))
                    .foregroundColor(.orange)
                Text(BackupState.lastExportAt(for: vault.mode) == nil ? "还没备份过，导出一个加密包吧" : "距上次备份已超过 60 天")
                    .font(.system(size: 14))
                    .foregroundColor(.primary)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.secondary)
            }
            .padding(.horizontal, 14)
            .frame(height: 46)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color(.secondarySystemBackground)))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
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
                    .foregroundColor(.primary)
                Text("\(intruders.items.count) 条")
                    .font(.system(size: 14))
                    .foregroundColor(.secondary)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.secondary)
            }
            .padding(.horizontal, 14)
            .frame(height: 50)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color(.secondarySystemBackground)))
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

    var body: some View {
        let counts = vault.counts(in: album.id)
        return Color.clear
            .aspectRatio(4.0 / 5.0, contentMode: .fit)
            .overlay {
                ZStack(alignment: .bottomLeading) {
                    Rectangle().fill(Color(.tertiarySystemBackground))
                    if let cover {
                        FillImage(image: cover)
                    } else {
                        Image(systemName: counts.photos + counts.videos == 0 ? "folder" : "photo.on.rectangle.angled")
                            .font(.system(size: 34, weight: .ultraLight))
                            .foregroundColor(Color(white: 0.38))
                    }

                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0.42),
                            .init(color: .black.opacity(0.34), location: 0.72),
                            .init(color: .black.opacity(0.82), location: 1)
                        ],
                        startPoint: .top, endPoint: .bottom
                    )

                    VStack(alignment: .leading, spacing: 5) {
                        Text(album.name)
                            .font(.system(size: 20, weight: .bold))
                            .foregroundColor(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.78)
                            .shadow(color: .black.opacity(0.35), radius: 4, y: 1)

                        HStack(spacing: 10) {
                            HStack(spacing: 3) {
                                Image(systemName: "photo")
                                    .font(.system(size: 11, weight: .medium))
                                Text("\(counts.photos)")
                                    .font(.system(size: 12.5))
                            }
                            if counts.videos > 0 {
                                HStack(spacing: 3) {
                                    Image(systemName: "video")
                                        .font(.system(size: 11, weight: .medium))
                                    Text("\(counts.videos)")
                                        .font(.system(size: 12.5))
                                }
                            }
                        }
                        .foregroundColor(.white.opacity(0.84))
                    }
                    .padding(.leading, 13)
                    .padding(.trailing, 42)
                    .padding(.bottom, 12)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(alignment: .topTrailing) {
                if album.pinnedAt != nil {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.white.opacity(0.9))
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(Color.black.opacity(0.4)))
                        .padding(10)
                }
            }
            .task(id: "\(album.customCover ?? album.coverItemId ?? "auto")-\(counts.photos)-\(counts.videos)-\(vault.coverRevision[album.id] ?? 0)") {
                cover = nil
                if album.customCover != nil {
                    cover = await ThumbCache.shared.customCover(vault: vault, album: album)
                    return
                }
                guard let item = vault.coverItem(for: album) else { return }
                cover = await ThumbCache.shared.thumb(vault: vault, item: item)
            }
    }
}

// MARK: - 相册详情

struct AlbumDetailView: View {
    @ObservedObject var vault: Vault
    let albumId: String
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var viewer: PhotoViewerCoordinator

    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var importing = false
    @State private var progressText = ""
    @State private var cellFrames: [String: CGRect] = [:]
    @State private var selecting = false
    @State private var selected = Set<String>()
    @State private var showMove = false
    @State private var confirmDelete = false
    @State private var importFailures: [PhotosPickerItem] = []
    @State private var importNotice: String?
    @State private var noticeTitle = "导入结果"
    @State private var dupSkipped = 0
    @State private var exporting = false
    @State private var suppressTapFor: String?
    @State private var showPicker = false
    @State private var pendingDeleteIds: [String] = []

    private let columns = [
        GridItem(.flexible(), spacing: 3),
        GridItem(.flexible(), spacing: 3),
        GridItem(.flexible(), spacing: 3)
    ]

    private var album: Album? { vault.album(albumId) }
    private var photos: [VaultItem] { vault.items(in: albumId) }

    var body: some View {
        ZStack {
            Color(.systemBackground).ignoresSafeArea()

            ScrollView {
                LazyVGrid(columns: columns, spacing: 3) {
                    ForEach(photos) { item in
                        Button {
                            let pending = suppressTapFor
                            suppressTapFor = nil
                            if pending == item.id { return }
                            if selecting {
                                toggle(item)
                            } else if let idx = photos.firstIndex(of: item) {
                                let frame = cellFrames[item.id] ?? .zero
                                viewer.present(vault: vault, items: photos, startIndex: idx,
                                               sourceFrame: frame,
                                               frameFor: { id in cellFrames[id] },
                                               image: ThumbCache.shared.cached(item.id))
                            }
                        } label: {
                            ThumbCell(vault: vault, item: item)
                                .overlay {
                                    if selected.contains(item.id) {
                                        Theme.blue.opacity(0.16)
                                    }
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                                .overlay(alignment: .topTrailing) {
                                    if selecting {
                                        Image(systemName: selected.contains(item.id) ? "checkmark.circle.fill" : "circle")
                                            .font(.system(size: 20))
                                            .foregroundColor(selected.contains(item.id) ? Theme.blue : .white)
                                            .padding(6)
                                            .scaleEffect(selected.contains(item.id) ? 1 : 0.9)
                                            .animation(.spring(response: 0.28, dampingFraction: 0.45),
                                                       value: selected.contains(item.id))
                                    }
                                }
                        }
                        .buttonStyle(PressScaleStyle(scale: 0.96, dim: 0.16, corner: 4))
                        .background {
                            GeometryReader { geo in
                                Color.clear.preference(
                                    key: ThumbFramePreferenceKey.self,
                                    value: [item.id: geo.frame(in: .global)]
                                )
                            }
                        }
                        .simultaneousGesture(
                            LongPressGesture(minimumDuration: 0.4)
                                .onEnded { _ in enterSelection(item) }
                        )
                    }
                }
                .padding(.horizontal, 3)
                .padding(.bottom, 90)
                .onPreferenceChange(ThumbFramePreferenceKey.self) { frames in
                    cellFrames = frames
                }
            }

            if photos.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.system(size: 44, weight: .ultraLight))
                        .foregroundColor(Color(white: 0.35))
                    Text("这个相册还没有照片")
                        .font(.system(size: 16))
                        .foregroundColor(.secondary)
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
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            if importNotice != nil {
                NoticeCard(
                    title: noticeTitle,
                    message: importNotice ?? "",
                    deleteCount: pendingDeleteIds.count,
                    canRetry: !importFailures.isEmpty,
                    onDelete: {
                        importNotice = nil
                        Task { await deleteOriginals() }
                    },
                    onRetry: {
                        importNotice = nil
                        Task { await retryFailed() }
                    },
                    onClose: { closeNotice() }
                )
                .zIndex(20)
            }
        }
        .animation(.easeOut(duration: 0.18), value: importNotice)
        .animation(.spring(response: 0.34, dampingFraction: 0.88), value: selecting)
        // 预览时把导航栏一起藏掉，否则它会盖在查看器上方，看起来像“卡住”
        // 补 44pt 顶部安全区，导航栏消失时列表不会整体上移，缩略图起落位置仍然对得上
        .safeAreaInset(edge: .top, spacing: 0) {
            if viewer.isPresented {
                Color.clear.frame(height: 44)
            }
        }
        .toolbar(viewer.isPresented ? .hidden : .visible, for: .navigationBar)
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
                Button {
                    preparePicker()
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 20))
                }
                .disabled(importing)
            }
        }
        // 必须把 photoLibrary 交给选择器，否则 PhotosPickerItem.itemIdentifier 恒为 nil，
        // 就永远拿不到系统相册里的原始 asset，也就没法在导入后删原图
        .photosPicker(isPresented: $showPicker, selection: $pickerItems, maxSelectionCount: 0,
                      matching: .any(of: [.images, .videos]),
                      photoLibrary: PHPhotoLibrary.shared())
        .onChange(of: pickerItems) { newValue in
            guard !newValue.isEmpty else { return }
            let batch = newValue
            pickerItems = []
            Task { await importPhotos(batch) }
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
            Text("会先放进回收站，" + TrashRetention.deleteHint)
        }
    }

    private var selectionBar: some View {
        HStack(spacing: 10) {
            Text("已选 \(selected.count) 张")
                .font(.system(size: 14))
                .foregroundColor(.primary)
                .lineLimit(1)
            Spacer()
            if selected.count == 1,
               let only = photos.first(where: { selected.contains($0.id) }),
               let album {
                Menu {
                    Button {
                        Haptics.success()
                        vault.setCover(only, for: album)
                    } label: {
                        Label("设为封面", systemImage: "rectangle.on.rectangle")
                    }
                    if album.coverItemId == only.id {
                        Button {
                            vault.clearCover(album)
                        } label: {
                            Label("恢复默认封面", systemImage: "arrow.counterclockwise")
                        }
                    }
                } label: {
                    Image(systemName: "rectangle.on.rectangle")
                        .font(.system(size: 15))
                }
                .accessibilityLabel("封面")
            }
            Button {
                Haptics.selection()
                if selected.count == photos.count && !photos.isEmpty {
                    selected.removeAll()
                } else {
                    selected = Set(photos.map { $0.id })
                }
            } label: {
                Text(selected.count == photos.count && !photos.isEmpty ? "取消全选" : "全选")
                    .font(.system(size: 14))
            }
            Button {
                showMove = true
            } label: {
                Label("移动", systemImage: "folder")
                    .font(.system(size: 14))
            }
            .disabled(selected.isEmpty)
            Button {
                exportSelected()
            } label: {
                if exporting {
                    ProgressView()
                } else {
                    Label("导出", systemImage: "square.and.arrow.down")
                        .font(.system(size: 14))
                }
            }
            .disabled(selected.isEmpty || exporting)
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
            Color(.systemBackground).opacity(0.85).ignoresSafeArea()
            VStack(spacing: 14) {
                ProgressView()
                Text(progressText.isEmpty ? "正在导入" : progressText)
                    .font(.system(size: 15))
                    .foregroundColor(.primary)
            }
            .padding(28)
            .background(RoundedRectangle(cornerRadius: 16).fill(Color(.tertiarySystemBackground)))
        }
    }

    /// 长按格子：直接进多选并选中它，不再弹菜单
    private func enterSelection(_ item: VaultItem) {
        Haptics.selection()
        suppressTapFor = item.id
        if selecting {
            toggle(item)
        } else {
            withAnimation(.spring(response: 0.34, dampingFraction: 0.88)) {
                selecting = true
                selected = [item.id]
            }
        }
    }

    private func toggle(_ item: VaultItem) {
        Haptics.selection()
        if selected.contains(item.id) {
            selected.remove(item.id)
        } else {
            selected.insert(item.id)
        }
    }

    @MainActor
    private func importPhotos(_ items: [PhotosPickerItem]) async {
        importing = true
        dupSkipped = 0
        var failed: [PhotosPickerItem] = []
        var imported = 0
        var originIdentifiers: [String] = []

        if Vault.freeDiskBytes < 300 * 1024 * 1024 {
            importing = false
            importNotice = "手机剩余空间不足 300MB，先清理再导入。"
            return
        }

        for (idx, item) in items.enumerated() {
            progressText = "正在导入 \(idx + 1)/\(items.count)"
            let isVideo = item.supportedContentTypes.contains { $0.conforms(to: .movie) }
            if isVideo {
                guard let movie = try? await item.loadTransferable(type: PickedMovie.self) else {
                    failed.append(item)
                    continue
                }
                defer { try? FileManager.default.removeItem(at: movie.url) }
                switch await vault.addVideo(fileURL: movie.url, albumId: albumId) {
                case .added:
                    imported += 1
                    if let ident = item.itemIdentifier { originIdentifiers.append(ident) }
                case .duplicate:
                    dupSkipped += 1
                case .failed:
                    failed.append(item)
                }
            } else {
                guard let data = try? await item.loadTransferable(type: Data.self) else {
                    failed.append(item)
                    continue
                }
                if vault.knownHashes.contains(Vault.sha256(data)) {
                    dupSkipped += 1
                    continue
                }
                if vault.addPhoto(data: data, albumId: albumId) != nil {
                    imported += 1
                    if let ident = item.itemIdentifier { originIdentifiers.append(ident) }
                } else {
                    failed.append(item)
                }
            }
        }

        progressText = ""
        importing = false
        importFailures = failed
        pendingDeleteIds = originIdentifiers
        noticeTitle = "导入结果"

        var parts: [String] = []
        if imported > 0 { parts.append("导入 \(imported) 个") }
        if dupSkipped > 0 { parts.append("跳过重复 \(dupSkipped) 个") }
        if !failed.isEmpty { parts.append("失败 \(failed.count) 个") }
        var text = parts.isEmpty ? "没有可导入的内容" : parts.joined(separator: "，")
        if imported > 0 && originIdentifiers.isEmpty {
            let st = PHPhotoLibrary.authorizationStatus(for: .readWrite)
            if st != .authorized && st != .limited {
                text += "\n没有相册权限，删不了原图。"
            }
        }
        importNotice = text
        if imported > 0 { Haptics.success() } else if !failed.isEmpty { Haptics.error() }
    }

    /// 打开选择器前先要一次相册权限：只有这样拿到的 PhotosPickerItem 才带 asset 标识，
    /// 导入完才有办法把系统相册里的原图删掉
    private func preparePicker() {
        Task {
            let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
            if status == .notDetermined {
                app.beginSystemUI()
                _ = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
                app.endSystemUI()
            }
            showPicker = true
        }
    }

    private func deleteOriginals() async {
        let ids = pendingDeleteIds
        pendingDeleteIds = []
        guard !ids.isEmpty else { return }
        try? await Task.sleep(nanoseconds: 400_000_000)

        // 删照片会弹系统确认框，期间 App 会 inactive，别让相册在这一下被收起再放回
        app.beginSystemUI()
        defer { app.endSystemUI() }

        var status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if status == .notDetermined {
            status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        }
        guard status == .authorized || status == .limited else {
            noticeTitle = "删除原图"
            importNotice = "没有相册权限，删不了。需要的话到 设置 › 隐私与安全性 › 照片 里允许访问。"
            return
        }

        let assets = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        guard assets.count > 0 else {
            noticeTitle = "删除原图"
            importNotice = "这些原图已经不在系统相册里了。"
            return
        }

        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.deleteAssets(assets)
            }
            Haptics.success()
            noticeTitle = "已删除原图"
            importNotice = "从系统相册删掉了 \(assets.count) 个。"
        } catch {
            Haptics.error()
            noticeTitle = "删除原图失败"
            importNotice = "系统没让删。照片可能在 iCloud 云端，或者正被别的 App 占着。"
        }
    }

    private func closeNotice() {
        importNotice = nil
    }

    @MainActor
    private func exportSelected() {
        let picked = photos.filter { selected.contains($0.id) }
        guard !picked.isEmpty else { return }
        exporting = true
        Task { @MainActor in
            let outcome = await PhotoExporter.save(items: picked, vault: vault)
            exporting = false
            noticeTitle = "导出"
            importNotice = PhotoExporter.message(outcome)
            if case .saved = outcome {
                Haptics.success()
                selected.removeAll()
                selecting = false
            } else {
                Haptics.warning()
            }
        }
    }

    @MainActor
    private func retryFailed() async {
        guard !importFailures.isEmpty else { return }
        let again = importFailures
        importFailures = []
        await importPhotos(again)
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
                                .foregroundColor(.secondary)
                        }
                    }
                    .listRowBackground(Color(.secondarySystemBackground))
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color(.systemBackground).ignoresSafeArea())
            .navigationTitle("移动到")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }
}

// MARK: - 回收站

struct TrashView: View {
    @ObservedObject var vault: Vault
    @Environment(\.dismiss) private var dismiss

    @State private var confirmEmpty = false
    @State private var confirmDeleteSelected = false
    @State private var selecting = false
    @State private var selected = Set<String>()

    private let columns = [
        GridItem(.flexible(), spacing: 3),
        GridItem(.flexible(), spacing: 3),
        GridItem(.flexible(), spacing: 3)
    ]

    private var selectedItems: [VaultItem] {
        vault.trashedItems.filter { selected.contains($0.id) }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color(.systemBackground).ignoresSafeArea()

                if vault.trashedItems.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "trash")
                            .font(.system(size: 38, weight: .ultraLight))
                            .foregroundColor(Color(white: 0.35))
                        Text("回收站是空的")
                            .font(.system(size: 16))
                            .foregroundColor(.secondary)
                    }
                } else {
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 3) {
                            ForEach(vault.trashedItems) { item in
                                ThumbCell(vault: vault, item: item)
                                    .overlay {
                                        if selected.contains(item.id) {
                                            Theme.blue.opacity(0.16)
                                        }
                                    }
                                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                                    .overlay(alignment: .topTrailing) {
                                        if selecting {
                                            Image(systemName: selected.contains(item.id) ? "checkmark.circle.fill" : "circle")
                                                .font(.system(size: 20))
                                                .foregroundColor(selected.contains(item.id) ? Theme.blue : .white)
                                                .padding(6)
                                                .scaleEffect(selected.contains(item.id) ? 1 : 0.9)
                                                .animation(.spring(response: 0.28, dampingFraction: 0.45),
                                                           value: selected.contains(item.id))
                                        }
                                    }
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        if selecting { toggle(item) }
                                    }
                                    .contextMenu {
                                        if !selecting {
                                            Button {
                                                Haptics.success()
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
                        }
                        .padding(.horizontal, 3)
                        .padding(.bottom, selecting ? 90 : 20)
                    }
                }

                if selecting {
                    VStack {
                        Spacer()
                        selectionBar
                    }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.spring(response: 0.34, dampingFraction: 0.88), value: selecting)
            .navigationTitle("回收站")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    if selecting {
                        Button {
                        toggleSelectAll()
                    } label: {
                        Text(isAllSelected ? "取消全选" : "全选")
                            .font(.system(size: 16))
                    }
                    } else {
                        Button("关闭") { dismiss() }
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    if selecting {
                        Button("取消") { exitSelection() }
                    } else {
                        HStack(spacing: 16) {
                            Button("选择") {
                                withAnimation(.spring(response: 0.34, dampingFraction: 0.88)) {
                                    selecting = true
                                }
                            }
                            .disabled(vault.trashedItems.isEmpty)
                            Button("清空") { confirmEmpty = true }
                                .disabled(vault.trashedItems.isEmpty)
                        }
                    }
                }
            }
            .confirmationDialog("彻底清空回收站？", isPresented: $confirmEmpty, titleVisibility: .visible) {
                Button("清空", role: .destructive) {
                    vault.emptyTrash()
                    selected.removeAll()
                    selecting = false
                }
                Button("取消", role: .cancel) { }
            } message: {
                Text("清空后无法恢复。")
            }
            .confirmationDialog("彻底删除选中的 \(selected.count) 个？", isPresented: $confirmDeleteSelected, titleVisibility: .visible) {
                Button("彻底删除", role: .destructive) { deleteSelected() }
                Button("取消", role: .cancel) { }
            } message: {
                Text("删除后无法恢复。")
            }
        }
    }

    private var selectionBar: some View {
        HStack(spacing: 14) {
            Text("已选 \(selected.count) 个")
                .font(.system(size: 14))
                .foregroundColor(.primary)
                .lineLimit(1)
            Spacer()
            Button {
                restoreSelected()
            } label: {
                Label("恢复", systemImage: "arrow.uturn.backward")
                    .font(.system(size: 14))
            }
            .disabled(selected.isEmpty)
            Button {
                confirmDeleteSelected = true
            } label: {
                Label("彻底删除", systemImage: "trash")
                    .font(.system(size: 14))
                    .foregroundColor(.red)
            }
            .disabled(selected.isEmpty)
        }
        .padding(.horizontal, 18)
        .frame(height: 54)
        .background(.ultraThinMaterial)
    }

    private var isAllSelected: Bool {
        !vault.trashedItems.isEmpty && selected.count == vault.trashedItems.count
    }

    private func toggle(_ item: VaultItem) {
        Haptics.selection()
        if selected.contains(item.id) {
            selected.remove(item.id)
        } else {
            selected.insert(item.id)
        }
    }

    private func toggleSelectAll() {
        Haptics.selection()
        if isAllSelected {
            selected.removeAll()
        } else {
            selected = Set(vault.trashedItems.map { $0.id })
        }
    }

    private func restoreSelected() {
        let list = selectedItems
        guard !list.isEmpty else { return }
        Haptics.success()
        vault.restore(list)
        exitSelection()
    }

    private func deleteSelected() {
        let list = selectedItems
        guard !list.isEmpty else { return }
        vault.deleteForever(list)
        exitSelection()
    }

    private func exitSelection() {
        withAnimation(.spring(response: 0.34, dampingFraction: 0.88)) {
            selecting = false
        }
        selected.removeAll()
    }
}

// MARK: - 改封面

struct CoverPickerSheet: View {
    @ObservedObject var vault: Vault
    let album: Album
    @Environment(\.dismiss) private var dismiss

    @State private var photoItem: PhotosPickerItem?
    @State private var showFileImporter = false
    @State private var errorText: String?
    @State private var busy = false

    private var photos: [VaultItem] { vault.items(in: album.id) }

    private let columns = [
        GridItem(.flexible(), spacing: 3),
        GridItem(.flexible(), spacing: 3),
        GridItem(.flexible(), spacing: 3)
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 12) {
                        PhotosPicker(selection: $photoItem, matching: .images) {
                            sourceLabel("从照片选", icon: "photo.on.rectangle")
                        }
                        Button {
                            showFileImporter = true
                        } label: {
                            sourceLabel("从文件选", icon: "folder")
                        }
                    }
                    .padding(.horizontal, 16)

                    if photos.isEmpty {
                        Text("这个相册还是空的，先用上面两个按钮挑一张当封面。")
                            .font(.system(size: 13))
                            .foregroundColor(.secondary)
                            .padding(.horizontal, 16)
                    } else {
                        Text("或从相册里挑一张")
                            .font(.system(size: 13))
                            .foregroundColor(.secondary)
                            .padding(.horizontal, 16)

                        LazyVGrid(columns: columns, spacing: 3) {
                            ForEach(photos) { item in
                                Button {
                                    vault.setCover(item, for: album)
                                    Haptics.success()
                                    dismiss()
                                } label: {
                                    ThumbCell(vault: vault, item: item)
                                        .overlay(alignment: .topTrailing) {
                                            if album.customCover == nil && album.coverItemId == item.id {
                                                Image(systemName: "checkmark.circle.fill")
                                                    .font(.system(size: 18))
                                                    .foregroundColor(Theme.blue)
                                                    .padding(5)
                                            }
                                        }
                                }
                                .buttonStyle(PressScaleStyle(scale: 0.96, dim: 0.16, corner: 4))
                            }
                        }
                        .padding(.horizontal, 3)
                    }

                    Button(role: .destructive) {
                        vault.clearCover(album)
                        Haptics.tap()
                        dismiss()
                    } label: {
                        Text("恢复默认封面")
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .background(RoundedRectangle(cornerRadius: 10).fill(Color(.secondarySystemBackground)))
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 6)
                }
                .padding(.vertical, 16)
            }
            .navigationTitle("改封面")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
            .overlay {
                if busy {
                    ZStack {
                        Color.black.opacity(0.12).ignoresSafeArea()
                        ProgressView()
                            .padding(20)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    }
                }
            }
            .onChange(of: photoItem) { item in
                guard let item else { return }
                Task { await loadPhoto(item) }
            }
            .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.image]) { result in
                if case .success(let url) = result { loadFile(url) }
            }
            .alert("换封面失败", isPresented: Binding(
                get: { errorText != nil },
                set: { if !$0 { errorText = nil } }
            )) {
                Button("好", role: .cancel) { errorText = nil }
            } message: {
                Text(errorText ?? "")
            }
        }
    }

    private func sourceLabel(_ title: String, icon: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
            Text(title)
        }
        .font(.system(size: 15))
        .foregroundColor(.primary)
        .frame(maxWidth: .infinity)
        .frame(height: 44)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(.secondarySystemBackground)))
    }

    private func loadPhoto(_ item: PhotosPickerItem) async {
        busy = true
        defer {
            busy = false
            photoItem = nil
        }
        guard let data = try? await item.loadTransferable(type: Data.self),
              let image = UIImage(data: data) else {
            errorText = "这张图片读不出来，换一张试试"
            return
        }
        apply(image)
    }

    private func loadFile(_ url: URL) {
        busy = true
        defer { busy = false }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url), let image = UIImage(data: data) else {
            errorText = "这个文件不是图片，或者读不出来"
            return
        }
        apply(image)
    }

    private func apply(_ image: UIImage) {
        if vault.setCustomCover(image, for: album) {
            Haptics.success()
            dismiss()
        } else {
            errorText = "保存失败，可能是空间不够"
        }
    }
}

// MARK: - 按压样式

/// 按下缩一点、压暗一点，松手用 spring 弹回（会略微过冲）
struct PressScaleStyle: ButtonStyle {
    var scale: CGFloat = 0.96
    var dim: Double = 0.16
    var corner: CGFloat = 4

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .overlay {
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .fill(Color.black.opacity(configuration.isPressed ? dim : 0))
            }
            .animation(configuration.isPressed
                       ? nil
                       : .spring(response: 0.34, dampingFraction: 0.55),
                       value: configuration.isPressed)
    }
}

// MARK: - 缩略图

struct ThumbCell: View {
    let vault: Vault
    let item: VaultItem
    @State private var image: UIImage?
    @State private var appeared = false

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                ZStack {
                    Rectangle().fill(Color(.tertiarySystemBackground))
                    if let image {
                        FillImage(image: image)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        .scaleEffect(appeared ? 1 : 0.9)
        .opacity(appeared ? 1 : 0)
        .onAppear {
            guard !appeared else { return }
            if Date().timeIntervalSince(item.createdAt) < 6 {
                withAnimation(.easeOut(duration: 0.26)) { appeared = true }
            } else {
                appeared = true
            }
        }
        .overlay(alignment: .bottomLeading) {
            if item.kind == "video" {
                HStack(spacing: 3) {
                    Image(systemName: "play.fill").font(.system(size: 9))
                    if let d = item.duration, d > 0 {
                        Text(Vault.durationText(d)).font(.system(size: 10, weight: .medium))
                    }
                }
                .foregroundColor(.white)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(Capsule().fill(Color.black.opacity(0.55)))
                .padding(5)
            }
        }
        .contentShape(Rectangle())
        .task(id: item.id) {
            if image == nil {
                image = await ThumbCache.shared.thumb(vault: vault, item: item)
            }
        }
    }
}


// MARK: - 视频取件

struct PickedMovie: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { movie in
            SentTransferredFile(movie.url)
        } importing: { received in
            let ext = received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension
            let copy = FileManager.default.temporaryDirectory
                .appendingPathComponent("import-\(UUID().uuidString).\(ext)")
            try? FileManager.default.removeItem(at: copy)
            try FileManager.default.copyItem(at: received.file, to: copy)
            return PickedMovie(url: copy)
        }
    }
}
