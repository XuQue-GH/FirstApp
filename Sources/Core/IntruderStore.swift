import Foundation
import UIKit
import CryptoKit

struct IntruderShot: Codable, Identifiable, Equatable {
    enum Kind: String, Codable { case photo, video }

    var id: String
    var createdAt: Date
    var kind: Kind = .photo

    init(id: String, createdAt: Date, kind: Kind = .photo) {
        self.id = id
        self.createdAt = createdAt
        self.kind = kind
    }

    enum CodingKeys: String, CodingKey { case id, createdAt, kind }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        kind = (try? container.decode(Kind.self, forKey: .kind)) ?? .photo
    }
}

/// 闯入者照片的独立加密仓库。
/// 它必须在“还没解锁、拿不到数据密钥”的时候也能写，所以用钥匙串里另一把设备密钥单独加密。
final class IntruderStore: ObservableObject {
    static let shared = IntruderStore()

    @Published private(set) var items: [IntruderShot] = []

    private let fm = FileManager.default
    private var key: SymmetricKey?

    private var root: URL {
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("PrivateAlbum", isDirectory: true)
            .appendingPathComponent("Intruder", isDirectory: true)
    }

    private var keyFile: URL { root.appendingPathComponent(".k") }
    private var manifestURL: URL { root.appendingPathComponent("manifest.enc") }
    private var keyAccount: String { "intruder.key" }

    private init() {
        prepare()
        load()
    }

    // MARK: 密钥

    private func prepare() {
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        try? fm.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                              ofItemAtPath: root.path)

        if let data = Keychain.get(keyAccount), data.count == 32 {
            key = SymmetricKey(data: data)
            return
        }
        if let data = try? Data(contentsOf: keyFile), data.count == 32 {
            key = SymmetricKey(data: data)
            Keychain.save(data, account: keyAccount)
            return
        }
        let fresh = VaultCrypto.randomBytes(32)
        key = SymmetricKey(data: fresh)
        Keychain.save(fresh, account: keyAccount)
        try? fresh.write(to: keyFile, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    // MARK: 读写

    private func load() {
        guard let k = key,
              let cipher = try? Data(contentsOf: manifestURL),
              let plain = VaultCrypto.decrypt(cipher, key: k),
              let list = try? JSONDecoder().decode([IntruderShot].self, from: plain) else {
            items = []
            return
        }
        items = list.sorted { $0.createdAt > $1.createdAt }
    }

    private func persist() {
        guard let k = key, let plain = try? JSONEncoder().encode(items) else { return }
        let cipher = VaultCrypto.encrypt(plain, key: k)
        try? cipher.write(to: manifestURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private func fileURL(_ id: String) -> URL { root.appendingPathComponent("\(id).bin") }

    @discardableResult
    func add(_ data: Data, kind: IntruderShot.Kind = .photo) -> Bool {
        guard let k = key, !data.isEmpty else { return false }
        let id = UUID().uuidString
        let cipher = VaultCrypto.encrypt(data, key: k)
        guard !cipher.isEmpty else { return false }
        do {
            try cipher.write(to: fileURL(id), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            return false
        }
        items.insert(IntruderShot(id: id, createdAt: Date(), kind: kind), at: 0)
        persist()
        return true
    }

    func image(for shot: IntruderShot) -> UIImage? {
        guard shot.kind == .photo, let plain = decryptedData(for: shot) else { return nil }
        return UIImage(data: plain)
    }

    private func decryptedData(for shot: IntruderShot) -> Data? {
        guard let k = key,
              let cipher = try? Data(contentsOf: fileURL(shot.id)),
              let plain = VaultCrypto.decrypt(cipher, key: k) else { return nil }
        return plain
    }

    /// 解密到临时文件给 AVPlayer 播，用完删
    func videoTempURL(for shot: IntruderShot) -> URL? {
        guard shot.kind == .video, let plain = decryptedData(for: shot) else { return nil }
        let url = fm.temporaryDirectory.appendingPathComponent("intruder-\(shot.id).mp4")
        do {
            try plain.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    func removeTempFile(_ url: URL) {
        try? fm.removeItem(at: url)
    }

    func delete(_ shot: IntruderShot) {
        try? fm.removeItem(at: fileURL(shot.id))
        items.removeAll { $0.id == shot.id }
        persist()
    }

    func clearAll() {
        for shot in items {
            try? fm.removeItem(at: fileURL(shot.id))
        }
        items.removeAll()
        persist()
    }

    var count: Int { items.count }
}
