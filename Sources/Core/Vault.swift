import Foundation
import UIKit
import ImageIO
import CryptoKit
import AVFoundation

/// 回收站保留天数。0 表示不自动清理。
enum TrashRetention {
    static let key = "trash.retentionDays"
    static let defaultDays = 30

    static var days: Int {
        UserDefaults.standard.object(forKey: key) as? Int ?? defaultDays
    }

    static var deleteHint: String {
        days == 0 ? "不会自动清理，需要手动清空回收站。" : "\(days) 天后才真正删除。"
    }
}

struct Album: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var createdAt: Date
    var coverItemId: String?
    /// 自定义封面的文件名（存在 Covers 目录里，加密）
    var customCover: String?
    /// 置顶时间，非空就排在网格最前
    var pinnedAt: Date? = nil
}

struct VaultItem: Codable, Identifiable, Equatable {
    var id: String
    var albumId: String
    var kind: String        // "photo"
    var createdAt: Date
    var bytes: Int
    var trashedAt: Date?
    var hash: String?       // 明文 SHA-256，用于导入去重
    var duration: Double?   // 视频时长
}

struct VaultManifest: Codable {
    var version: Int
    var albums: [Album]
    var items: [VaultItem]
}

/// 一个独立空间：真空间或第二空间，各自一把数据密钥、各自一个目录
final class Vault: ObservableObject {
    let mode: VaultMode
    private(set) var key: SymmetricKey
    let root: URL

    @Published private(set) var albums: [Album] = []
    @Published private(set) var items: [VaultItem] = []
    /// 封面改动计数器：同一张自定义封面被替换时文件名不变，靠它让卡片刷新
    @Published private(set) var coverRevision: [String: Int] = [:]

    static let defaultAlbumId = "photos"
    static let defaultAlbumName = "照片"

    // MARK: 位置

    static var baseDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("PrivateAlbum", isDirectory: true)
    }

    static var realRoot: URL { baseDir.appendingPathComponent("Vault", isDirectory: true) }
    static var decoyRoot: URL { baseDir.appendingPathComponent("VaultB", isDirectory: true) }

    static func ensureDirs() {
        let fm = FileManager.default
        for dir in [baseDir, realRoot, decoyRoot] {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try? fm.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: dir.path)
            VaultHeaderStore.shared.excludeFromBackup(dir)
        }
    }

    init(mode: VaultMode, key: SymmetricKey) {
        self.mode = mode
        self.key = key
        self.root = (mode == .real) ? Vault.realRoot : Vault.decoyRoot
    }

    // MARK: 打开

    func open() {
        let fm = FileManager.default
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        try? fm.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: root.path)
        VaultHeaderStore.shared.excludeFromBackup(root)
        loadManifest()
        purgeExpiredTrash()
        cleanupOrphans()
    }

    /// 崩溃/半途被杀会留下没有清单条目的 .bin/.thumb，以及没写完的 .part
    private func cleanupOrphans() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return }
        let ids = Set(items.map { $0.id })
        for url in files {
            let name = url.lastPathComponent
            if name.hasSuffix(".bin") {
                let id = String(name.dropLast(4))
                if !ids.contains(id) { try? fm.removeItem(at: url) }
            } else if name.hasSuffix(".thumb") {
                let id = String(name.dropLast(6))
                if !ids.contains(id) { try? fm.removeItem(at: url) }
            } else if name.hasSuffix(".part") {
                try? fm.removeItem(at: url)
            }
        }
    }

    func close() {
        items = []
        albums = []
    }

    // MARK: 清单

    private var manifestURL: URL { root.appendingPathComponent("manifest.enc") }

    private struct LegacyItem: Codable {
        var id: String
        var kind: String
        var createdAt: Date
        var bytes: Int
    }

    private func loadManifest() {
        guard let cipher = try? Data(contentsOf: manifestURL),
              let plain = VaultCrypto.decrypt(cipher, key: key) else {
            albums = [Album(id: Vault.defaultAlbumId, name: Vault.defaultAlbumName, createdAt: Date(), coverItemId: nil)]
            items = []
            return
        }

        if let manifest = try? JSONDecoder().decode(VaultManifest.self, from: plain) {
            albums = manifest.albums
            items = manifest.items.sorted { $0.createdAt > $1.createdAt }
            if albums.isEmpty {
                albums = [Album(id: Vault.defaultAlbumId, name: Vault.defaultAlbumName, createdAt: Date(), coverItemId: nil)]
            }
            return
        }

        // 0.2 及以前的扁平列表，迁移到默认相册
        if let legacy = try? JSONDecoder().decode([LegacyItem].self, from: plain) {
            let defaultAlbum = Album(id: Vault.defaultAlbumId, name: Vault.defaultAlbumName, createdAt: Date(), coverItemId: nil)
            albums = [defaultAlbum]
            items = legacy.map {
                VaultItem(id: $0.id, albumId: Vault.defaultAlbumId, kind: $0.kind,
                          createdAt: $0.createdAt, bytes: $0.bytes, trashedAt: nil)
            }.sorted { $0.createdAt > $1.createdAt }
            persist()
            return
        }

        albums = [Album(id: Vault.defaultAlbumId, name: Vault.defaultAlbumName, createdAt: Date(), coverItemId: nil)]
        items = []
    }

    /// 批量导入时先把清单写入攒起来，最后一次落盘
    private var suspendPersist = false

    func beginBatch() { suspendPersist = true }

    func endBatch() {
        suspendPersist = false
        persist()
    }

    /// 清单只允许一个写入者，避免两份快照互相覆盖
    private let writeQueue = DispatchQueue(label: "pa.vault.persist")
    @Published private(set) var storageFailed = false

    @discardableResult
    private func persist() -> Bool {
        guard !suspendPersist else { return true }
        let manifest = VaultManifest(version: 3, albums: albums, items: items)
        guard let plain = try? JSONEncoder().encode(manifest) else { return false }
        let cipher = VaultCrypto.encrypt(plain, key: key)
        guard !cipher.isEmpty else { return false }
        var ok = false
        writeQueue.sync {
            do {
                try cipher.write(to: manifestURL, options: [.atomic, .completeFileProtection])
                ok = true
            } catch {
                ok = false
            }
        }
        if !ok { storageFailed = true }
        return ok
    }

    // MARK: 查询

    var liveItems: [VaultItem] { items.filter { $0.trashedAt == nil } }
    var trashedItems: [VaultItem] { items.filter { $0.trashedAt != nil } }

    func items(in albumId: String) -> [VaultItem] {
        items.filter { $0.albumId == albumId && $0.trashedAt == nil }
    }

    func count(in albumId: String) -> Int {
        items(in: albumId).count
    }

    /// 分开数照片和视频，给文件夹卡片显示
    func counts(in albumId: String) -> (photos: Int, videos: Int) {
        var photos = 0
        var videos = 0
        for item in items(in: albumId) {
            if item.kind == "video" { videos += 1 } else { photos += 1 }
        }
        return (photos, videos)
    }

    func setPinned(_ album: Album, _ pinned: Bool) {
        guard let idx = albums.firstIndex(where: { $0.id == album.id }) else { return }
        albums[idx].pinnedAt = pinned ? Date() : nil
        persist()
    }

    func album(_ id: String) -> Album? {
        albums.first { $0.id == id }
    }

    // MARK: 相册

    @discardableResult
    func addAlbum(name: String) -> Album {
        let album = Album(id: UUID().uuidString, name: name, createdAt: Date(), coverItemId: nil)
        albums.append(album)
        persist()
        return album
    }

    func rename(_ album: Album, to name: String) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty,
              let idx = albums.firstIndex(where: { $0.id == album.id }) else { return }
        albums[idx].name = clean
        persist()
    }

    /// 删除相册：里面的照片进回收站
    func deleteAlbum(_ album: Album) {
        guard album.id != Vault.defaultAlbumId else { return }
        let now = Date()
        for idx in items.indices where items[idx].albumId == album.id && items[idx].trashedAt == nil {
            items[idx].trashedAt = now
        }
        albums.removeAll { $0.id == album.id }
        removeCustomCoverFile(album.id)
        ThumbCache.shared.evict("cover-\(album.id)")
        bumpCoverRevision(album.id)
        persist()
    }

    private func bumpCoverRevision(_ albumId: String) {
        coverRevision[albumId, default: 0] += 1
    }

    func setCover(_ item: VaultItem, for album: Album) {
        guard let idx = albums.firstIndex(where: { $0.id == album.id }) else { return }
        albums[idx].coverItemId = item.id
        albums[idx].customCover = nil
        removeCustomCoverFile(album.id)
        persist()
        ThumbCache.shared.evict("cover-\(album.id)")
        bumpCoverRevision(album.id)
    }

    func clearCover(_ album: Album) {
        guard let idx = albums.firstIndex(where: { $0.id == album.id }) else { return }
        albums[idx].coverItemId = nil
        albums[idx].customCover = nil
        removeCustomCoverFile(album.id)
        persist()
        ThumbCache.shared.evict("cover-\(album.id)")
        bumpCoverRevision(album.id)
    }

    // MARK: 自定义封面

    private var coversDir: URL { root.appendingPathComponent("Covers", isDirectory: true) }

    private func removeCustomCoverFile(_ albumId: String) {
        try? FileManager.default.removeItem(at: coversDir.appendingPathComponent("\(albumId).cover"))
    }

    /// 存一张自定义封面：缩到 1200 以内，AES-GCM 加密后放 Covers 目录
    @discardableResult
    func setCustomCover(_ image: UIImage, for album: Album) -> Bool {
        guard let idx = albums.firstIndex(where: { $0.id == album.id }) else { return false }
        guard let jpeg = Vault.coverJPEG(image) else { return false }
        let sealed = VaultCrypto.encrypt(jpeg, key: key)
        guard !sealed.isEmpty else { return false }
        let fm = FileManager.default
        try? fm.createDirectory(at: coversDir, withIntermediateDirectories: true)
        try? fm.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: coversDir.path)
        let url = coversDir.appendingPathComponent("\(album.id).cover")
        do {
            try sealed.write(to: url, options: .atomic)
        } catch {
            return false
        }
        albums[idx].customCover = "\(album.id).cover"
        albums[idx].coverItemId = nil
        persist()
        ThumbCache.shared.evict("cover-\(album.id)")
        bumpCoverRevision(album.id)
        return true
    }

    func customCoverImage(for album: Album) -> UIImage? {
        guard album.customCover != nil else { return nil }
        let url = coversDir.appendingPathComponent("\(album.id).cover")
        guard let sealed = try? Data(contentsOf: url),
              let plain = VaultCrypto.decrypt(sealed, key: key) else { return nil }
        return UIImage(data: plain)
    }

    private static func coverJPEG(_ image: UIImage, maxSide: CGFloat = 1200) -> Data? {
        let w = image.size.width, h = image.size.height
        guard w > 0, h > 0 else { return nil }
        let k = min(1, maxSide / max(w, h))
        let target = CGSize(width: max(1, floor(w * k)), height: max(1, floor(h * k)))
        let fmt = UIGraphicsImageRendererFormat.default()
        fmt.scale = 1
        fmt.opaque = true
        let renderer = UIGraphicsImageRenderer(size: target, format: fmt)
        let scaled = renderer.image { _ in image.draw(in: CGRect(origin: .zero, size: target)) }
        return scaled.jpegData(compressionQuality: 0.9)
    }

    /// 封面被删掉时自动回退到最新一张
    func coverItem(for album: Album) -> VaultItem? {
        let list = items(in: album.id)
        if let id = album.coverItemId, let hit = list.first(where: { $0.id == id }) {
            return hit
        }
        return list.first
    }

    // MARK: 文件路径

    private func fileURL(_ id: String) -> URL { root.appendingPathComponent("\(id).bin") }
    private func thumbURL(_ id: String) -> URL { root.appendingPathComponent("\(id).thumb") }

    // MARK: 增删改

    @discardableResult
    func addPhoto(data: Data, albumId: String? = nil) -> VaultItem? {
        guard !data.isEmpty, UIImage(data: data) != nil else { return nil }
        let id = UUID().uuidString
        let cipher = VaultCrypto.encrypt(data, key: key)
        guard !cipher.isEmpty else { return nil }
        do {
            try cipher.write(to: fileURL(id), options: [.atomic, .completeFileProtection])
        } catch {
            return nil
        }
        if let thumb = Vault.makeThumb(data, maxSide: 720) {
            let tCipher = VaultCrypto.encrypt(thumb, key: key)
            try? tCipher.write(to: thumbURL(id), options: [.atomic, .completeFileProtection])
        }
        let target = albumId ?? Vault.defaultAlbumId
        let item = VaultItem(id: id, albumId: target, kind: "photo",
                             createdAt: Date(), bytes: data.count, trashedAt: nil,
                             hash: Vault.sha256(data), duration: nil)
        items.insert(item, at: 0)
        guard persist() else {
            items.removeAll { $0.id == id }
            try? FileManager.default.removeItem(at: fileURL(id))
            try? FileManager.default.removeItem(at: thumbURL(id))
            return nil
        }
        return item
    }

    enum ImportOutcome {
        case added(VaultItem)
        case duplicate
        case failed
    }

    /// 视频：按 1MB 分块加密，导入再大的片子也不会把内存打爆
    func addVideo(fileURL source: URL, albumId: String? = nil) async -> ImportOutcome {
        let key = self.key
        let known = knownHashes
        let probeId = UUID().uuidString
        let dest = fileURL(probeId)
        let thumbDest = thumbURL(probeId)

        let result: (Int, String, Double)? = await Task.detached(priority: .userInitiated) { () -> (Int, String, Double)? in
            guard let hash = Vault.fileSHA256(source) else { return nil }
            if known.contains(hash) { return (0, hash, 0) }
            guard let size = Vault.streamEncrypt(source: source, dest: dest, key: key), size > 0 else {
                return nil
            }
            if let poster = Vault.makeVideoPoster(url: source) {
                let tCipher = VaultCrypto.encrypt(poster, key: key)
                try? tCipher.write(to: thumbDest, options: [.atomic, .completeFileProtection])
            }
            let seconds = CMTimeGetSeconds(AVURLAsset(url: source).duration)
            return (size, hash, seconds.isFinite ? seconds : 0)
        }.value

        guard let (size, hash, seconds) = result else { return .failed }
        guard size > 0 else { return .duplicate }

        let target = albumId ?? Vault.defaultAlbumId
        let item = VaultItem(id: probeId, albumId: target, kind: "video",
                             createdAt: Date(), bytes: size, trashedAt: nil,
                             hash: hash, duration: seconds > 0 ? seconds : nil)
        items.insert(item, at: 0)
        guard persist() else {
            items.removeAll { $0.id == probeId }
            try? FileManager.default.removeItem(at: dest)
            try? FileManager.default.removeItem(at: thumbDest)
            return .failed
        }
        return .added(item)
    }

    /// 加密包导入 / 导出用
    func plaintext(for item: VaultItem) -> Data? {
        if item.kind == "video" {
            return Vault.streamDecryptToData(source: fileURL(item.id), key: key)
        }
        guard let cipher = rawCipher(for: item) else { return nil }
        return VaultCrypto.decrypt(cipher, key: key)
    }

    func rawCipher(for item: VaultItem) -> Data? {
        try? Data(contentsOf: fileURL(item.id))
    }

    /// 按名字对齐相册，同名就用本机那份，避免把别的设备的 id 带进来
    func ensureAlbum(named sourceId: String, from albums: [Album]) -> String {
        guard let src = albums.first(where: { $0.id == sourceId }) else {
            return Vault.defaultAlbumId
        }
        if let hit = self.albums.first(where: { $0.name == src.name }) {
            return hit.id
        }
        let album = Album(id: UUID().uuidString, name: src.name, createdAt: Date(), coverItemId: nil)
        self.albums.append(album)
        persist()
        return album.id
    }

    /// 从加密包里还原一条：明文已经有了，这里只负责落盘和建档
    func importRawData(_ plain: Data, kind: String, albumId: String,
                       createdAt: Date, hash: String, duration: Double?) -> VaultItem? {
        let id = UUID().uuidString
        if kind == "video" {
            guard Vault.writeChunked(plain, to: fileURL(id), key: key) else { return nil }
        } else {
            let cipher = VaultCrypto.encrypt(plain, key: key)
            guard !cipher.isEmpty,
                  (try? cipher.write(to: fileURL(id), options: [.atomic, .completeFileProtection])) != nil else {
                return nil
            }
        }

        var thumbData: Data?
        if kind == "video" {
            let fm = FileManager.default
            try? fm.createDirectory(at: Vault.playbackDir, withIntermediateDirectories: true)
            let tmp = Vault.playbackDir.appendingPathComponent("import-\(id).mov")
            if (try? plain.write(to: tmp)) != nil {
                thumbData = Vault.makeVideoPoster(url: tmp)
                try? fm.removeItem(at: tmp)
            }
        } else {
            thumbData = Vault.makeThumb(plain, maxSide: 720)
        }
        if let thumbData {
            let tCipher = VaultCrypto.encrypt(thumbData, key: key)
            try? tCipher.write(to: thumbURL(id), options: [.atomic, .completeFileProtection])
        }

        let item = VaultItem(id: id, albumId: albumId, kind: kind,
                             createdAt: createdAt, bytes: plain.count, trashedAt: nil,
                             hash: hash, duration: duration)
        items.insert(item, at: 0)
        guard persist() else {
            items.removeAll { $0.id == id }
            try? FileManager.default.removeItem(at: fileURL(id))
            try? FileManager.default.removeItem(at: thumbURL(id))
            return nil
        }
        return item
    }

    /// 已存在的明文哈希，用于「内容相同就跳过」
    /// 回收站里的不算重复：删了再导回来应该是新的一张
    var knownHashes: Set<String> {
        Set(items.filter { $0.trashedAt == nil }.compactMap { $0.hash })
    }

    func move(_ list: [VaultItem], to albumId: String) {
        let ids = Set(list.map { $0.id })
        for idx in items.indices where ids.contains(items[idx].id) {
            items[idx].albumId = albumId
        }
        persist()
    }

    /// 进回收站
    func trash(_ list: [VaultItem]) {
        let ids = Set(list.map { $0.id })
        let now = Date()
        for idx in items.indices where ids.contains(items[idx].id) {
            items[idx].trashedAt = now
        }
        persist()
    }

    func restore(_ list: [VaultItem]) {
        let ids = Set(list.map { $0.id })
        for idx in items.indices where ids.contains(items[idx].id) {
            items[idx].trashedAt = nil
            // 相册已经被删掉的话，落到默认相册，不然恢复出来哪儿都看不到
            if !albums.contains(where: { $0.id == items[idx].albumId }) {
                items[idx].albumId = Vault.defaultAlbumId
            }
        }
        persist()
    }

    /// 彻底删除
    func deleteForever(_ list: [VaultItem]) {
        for item in list {
            try? FileManager.default.removeItem(at: fileURL(item.id))
            try? FileManager.default.removeItem(at: thumbURL(item.id))
            ThumbCache.shared.evict(item.id)
        }
        let ids = Set(list.map { $0.id })
        items.removeAll { ids.contains($0.id) }
        persist()
    }

    /// 回收站里超过设定的天数自动清掉；无限制时不动
    func purgeExpiredTrash() {
        let days = TrashRetention.days
        guard days > 0 else { return }
        let cutoff = Date().addingTimeInterval(-Double(days) * 24 * 3600)
        let expired = items.filter { item in
            if let t = item.trashedAt { return t < cutoff }
            return false
        }
        if !expired.isEmpty {
            deleteForever(expired)
        }
    }

    func emptyTrash() {
        deleteForever(trashedItems)
    }

    // MARK: 读取

    func image(for item: VaultItem) -> UIImage? {
        guard let cipher = try? Data(contentsOf: fileURL(item.id)),
              let plain = VaultCrypto.decrypt(cipher, key: key) else { return nil }
        return UIImage(data: plain)
    }

    func thumb(for item: VaultItem) -> UIImage? {
        if let cipher = try? Data(contentsOf: thumbURL(item.id)),
           let plain = VaultCrypto.decrypt(cipher, key: key),
           let img = UIImage(data: plain) {
            return img
        }
        return image(for: item)
    }

    func displayImage(for item: VaultItem, maxSide: CGFloat = 2400) -> UIImage? {
        guard let cipher = try? Data(contentsOf: fileURL(item.id)),
              let plain = VaultCrypto.decrypt(cipher, key: key) else { return nil }
        guard let source = CGImageSourceCreateWithData(plain as CFData, nil) else {
            return UIImage(data: plain)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSide
        ]
        if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
            return UIImage(cgImage: cgImage)
        }
        return UIImage(data: plain)
    }

    var totalBytes: Int {
        items.reduce(0) { $0 + $1.bytes }
    }

    var totalSizeText: String {
        ByteCountFormatter.string(fromByteCount: Int64(totalBytes), countStyle: .file)
    }

    /// 单个相册占用（含回收站里的，跟总占用对得上）
    func sizeText(for albumId: String) -> String {
        let bytes = items.filter { $0.albumId == albumId }.reduce(0) { $0 + $1.bytes }
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    // MARK: 缩略图

    // MARK: 视频临时明文

    static var playbackDir: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("play", isDirectory: true)
    }

    /// 明文只落在临时目录，退出播放或上锁就删掉
    func makeTempPlaintext(for item: VaultItem, ext: String) -> URL? {
        let fm = FileManager.default
        try? fm.createDirectory(at: Vault.playbackDir, withIntermediateDirectories: true)
        let url = Vault.playbackDir.appendingPathComponent("\(item.id).\(ext)")
        try? fm.removeItem(at: url)

        if item.kind == "video" {
            guard Vault.streamDecrypt(source: fileURL(item.id), dest: url, key: key) else { return nil }
            return url
        }
        guard let cipher = try? Data(contentsOf: fileURL(item.id)),
              let plain = VaultCrypto.decrypt(cipher, key: key) else { return nil }
        do {
            try plain.write(to: url, options: [.atomic, .completeFileProtection])
            return url
        } catch {
            return nil
        }
    }

    static func clearTempPlayback() {
        try? FileManager.default.removeItem(at: playbackDir)
    }

    static func durationText(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        let m = total / 60
        let sec = total % 60
        if m >= 60 {
            return String(format: "%d:%02d:%02d", m / 60, m % 60, sec)
        }
        return String(format: "%d:%02d", m, sec)
    }

    // MARK: 分块加解密

    private static let chunkSize = 1 << 20

    static func fileSHA256(_ url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try? handle.read(upToCount: chunkSize), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    @discardableResult
    static func streamEncrypt(source: URL, dest: URL, key: SymmetricKey) -> Int? {
        guard let input = try? FileHandle(forReadingFrom: source) else { return nil }
        defer { try? input.close() }
        let fm = FileManager.default
        try? fm.removeItem(at: dest)
        guard fm.createFile(atPath: dest.path, contents: nil),
              let out = try? FileHandle(forWritingTo: dest) else { return nil }
        defer { try? out.close() }

        var total = 0
        do {
            while let chunk = try input.read(upToCount: chunkSize), !chunk.isEmpty {
                let sealed = VaultCrypto.encrypt(chunk, key: key)
                guard !sealed.isEmpty else { return nil }
                var length = UInt32(sealed.count).bigEndian
                try out.write(contentsOf: Data(bytes: &length, count: 4))
                try out.write(contentsOf: sealed)
                total += chunk.count
            }
        } catch {
            return nil
        }
        try? fm.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: dest.path)
        return total
    }

    /// 已经拿到整段明文时（加密包导入），按同样的分块格式落盘
    static func writeChunked(_ plain: Data, to dest: URL, key: SymmetricKey) -> Bool {
        let fm = FileManager.default
        try? fm.removeItem(at: dest)
        guard fm.createFile(atPath: dest.path, contents: nil),
              let out = try? FileHandle(forWritingTo: dest) else { return false }
        defer { try? out.close() }

        var offset = 0
        do {
            while offset < plain.count {
                let end = min(offset + chunkSize, plain.count)
                let chunk = plain.subdata(in: offset..<end)
                let sealed = VaultCrypto.encrypt(chunk, key: key)
                guard !sealed.isEmpty else { return false }
                var length = UInt32(sealed.count).bigEndian
                try out.write(contentsOf: Data(bytes: &length, count: 4))
                try out.write(contentsOf: sealed)
                offset = end
            }
        } catch {
            return false
        }
        try? fm.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: dest.path)
        return true
    }

    static func streamDecrypt(source: URL, dest: URL, key: SymmetricKey) -> Bool {
        guard let input = try? FileHandle(forReadingFrom: source) else { return false }
        defer { try? input.close() }
        let fm = FileManager.default
        try? fm.removeItem(at: dest)
        guard fm.createFile(atPath: dest.path, contents: nil),
              let out = try? FileHandle(forWritingTo: dest) else { return false }
        defer { try? out.close() }
        var written = 0

        do {
            while true {
                guard let head = try input.read(upToCount: 4), head.count == 4 else { break }
                let b = [UInt8](head)
                let length = Int(UInt32(b[0]) << 24 | UInt32(b[1]) << 16 | UInt32(b[2]) << 8 | UInt32(b[3]))
                guard length > 0, length < 8 * 1024 * 1024 else { return false }
                guard let cipher = try input.read(upToCount: length), cipher.count == length else { return false }
                guard let plain = VaultCrypto.decrypt(cipher, key: key) else { return false }
                try out.write(contentsOf: plain)
                written += plain.count
            }
        } catch {
            return false
        }
        try? fm.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: dest.path)
        return written > 0
    }

    static func streamDecryptToData(source: URL, key: SymmetricKey) -> Data? {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("dec-\(UUID().uuidString).bin")
        defer { try? FileManager.default.removeItem(at: tmp) }
        guard streamDecrypt(source: source, dest: tmp, key: key) else { return nil }
        return try? Data(contentsOf: tmp)
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func makeVideoPoster(url: URL) -> Data? {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 720, height: 720)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.5, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.5, preferredTimescale: 600)
        let time = CMTime(seconds: 0.3, preferredTimescale: 600)
        guard let cg = try? generator.copyCGImage(at: time, actualTime: nil) else { return nil }
        return UIImage(cgImage: cg).jpegData(compressionQuality: 0.8)
    }

    /// 剩余可写空间
    static var freeDiskBytes: Int64 {
        let url = URL(fileURLWithPath: NSHomeDirectory())
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? 0
    }

    static func makeThumb(_ data: Data, maxSide: CGFloat) -> Data? {
        guard let img = UIImage(data: data) else { return nil }
        let w = img.size.width, h = img.size.height
        guard w > 0, h > 0 else { return nil }
        let scale = min(1, maxSide / max(w, h))
        let size = CGSize(width: max(1, w * scale), height: max(1, h * scale))
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let out = renderer.image { _ in
            UIColor.black.setFill()
            UIRectFill(CGRect(origin: .zero, size: size))
            img.draw(in: CGRect(origin: .zero, size: size))
        }
        return out.jpegData(compressionQuality: 0.82)
    }
}

/// 缩略图缓存，避免滚动时反复解密
final class ThumbCache {
    static let shared = ThumbCache()
    private let cache = NSCache<NSString, UIImage>()

    private init() {
        cache.countLimit = 300
        cache.totalCostLimit = 80 * 1024 * 1024
    }

    func clearAll() {
        cache.removeAllObjects()
    }

    func cached(_ id: String) -> UIImage? {
        cache.object(forKey: id as NSString)
    }

    func thumb(vault: Vault, item: VaultItem) async -> UIImage? {
        if let hit = cached(item.id) { return hit }
        let image = await Task.detached(priority: .userInitiated) { () -> UIImage? in
            vault.thumb(for: item)
        }.value
        if let image { cache.setObject(image, forKey: item.id as NSString) }
        return image
    }

    func evict(_ id: String) {
        cache.removeObject(forKey: id as NSString)
    }

    func customCover(vault: Vault, album: Album) async -> UIImage? {
        let key = "cover-\(album.id)"
        if let hit = cached(key) { return hit }
        let image = await Task.detached(priority: .userInitiated) { () -> UIImage? in
            vault.customCoverImage(for: album)
        }.value
        if let image { cache.setObject(image, forKey: key as NSString) }
        return image
    }
}
