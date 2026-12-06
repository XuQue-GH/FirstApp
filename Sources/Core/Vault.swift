import Foundation
import UIKit
import ImageIO
import CryptoKit

struct VaultItem: Codable, Identifiable, Equatable {
    var id: String
    var kind: String        // "photo"
    var createdAt: Date
    var bytes: Int
}

/// 一个独立空间：真空间或第二空间，各自一把数据密钥、各自一个目录
final class Vault: ObservableObject {
    let mode: VaultMode
    private(set) var key: SymmetricKey
    let root: URL

    @Published private(set) var items: [VaultItem] = []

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

    // MARK: 打开 / 关闭

    func open() {
        let fm = FileManager.default
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        try? fm.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: root.path)
        VaultHeaderStore.shared.excludeFromBackup(root)
        loadManifest()
    }

    func close() {
        items = []
    }

    // MARK: 清单

    private var manifestURL: URL { root.appendingPathComponent("manifest.enc") }

    private func loadManifest() {
        guard let cipher = try? Data(contentsOf: manifestURL),
              let plain = VaultCrypto.decrypt(cipher, key: key),
              let list = try? JSONDecoder().decode([VaultItem].self, from: plain) else {
            items = []
            return
        }
        items = list.sorted { $0.createdAt > $1.createdAt }
    }

    private func persist() {
        guard let plain = try? JSONEncoder().encode(items) else { return }
        let cipher = VaultCrypto.encrypt(plain, key: key)
        try? cipher.write(to: manifestURL, options: [.atomic, .completeFileProtection])
    }

    // MARK: 文件路径

    private func fileURL(_ id: String) -> URL { root.appendingPathComponent("\(id).bin") }
    private func thumbURL(_ id: String) -> URL { root.appendingPathComponent("\(id).thumb") }

    // MARK: 增删

    @discardableResult
    func addPhoto(data: Data) -> VaultItem? {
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
        let item = VaultItem(id: id, kind: "photo", createdAt: Date(), bytes: data.count)
        items.insert(item, at: 0)
        persist()
        return item
    }

    func delete(_ item: VaultItem) {
        try? FileManager.default.removeItem(at: fileURL(item.id))
        try? FileManager.default.removeItem(at: thumbURL(item.id))
        items.removeAll { $0.id == item.id }
        persist()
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

    /// 大图查看用，解密后按需降采样，避免一次吃掉几十兆内存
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

    // MARK: 缩略图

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
}
