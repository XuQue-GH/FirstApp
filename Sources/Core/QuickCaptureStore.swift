import Foundation
import CryptoKit
import UIKit

/// 未解锁时先拍下来的东西：用设备密钥单独加密存着，解锁后自动并进真空间。
/// 这样长按「÷」就能马上拍，不用先把相册打开。
final class QuickCaptureStore {
    static let shared = QuickCaptureStore()

    private let fm = FileManager.default
    private var key: SymmetricKey?

    private var root: URL {
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("PrivateAlbum", isDirectory: true)
            .appendingPathComponent("Capture", isDirectory: true)
    }

    private var keyFile: URL { root.appendingPathComponent(".k") }
    private var keyAccount: String { "capture.key" }

    private init() {
        prepare()
    }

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

    var pendingCount: Int {
        let files = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "p" || $0.pathExtension == "v" }.count
    }

    @discardableResult
    func savePhoto(_ data: Data) -> Bool {
        guard let key else { return false }
        let cipher = VaultCrypto.encrypt(data, key: key)
        guard !cipher.isEmpty else { return false }
        let url = root.appendingPathComponent("\(UUID().uuidString).p")
        do {
            try cipher.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return true
        } catch {
            return false
        }
    }

    @discardableResult
    func saveVideo(_ source: URL) -> Bool {
        guard let key else { return false }
        let dest = root.appendingPathComponent("\(UUID().uuidString).v")
        guard Vault.streamEncrypt(source: source, dest: dest, key: key) != nil else { return false }
        try? fm.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                              ofItemAtPath: dest.path)
        return true
    }

    /// 解锁之后调用，把暂存的东西搬进相册
    func importAll(into vault: Vault) {
        guard let key else { return }
        let files = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        guard !files.isEmpty else { return }

        for url in files where url.pathExtension == "p" {
            guard let cipher = try? Data(contentsOf: url),
                  let plain = VaultCrypto.decrypt(cipher, key: key) else { continue }
            if vault.addPhoto(data: plain) != nil {
                try? fm.removeItem(at: url)
            }
        }

        let videos = files.filter { $0.pathExtension == "v" }
        guard !videos.isEmpty else { return }
        Task { @MainActor in
            for url in videos {
                let tmp = FileManager.default.temporaryDirectory
                    .appendingPathComponent("cap-\(UUID().uuidString).mov")
                let ok = await Task.detached(priority: .userInitiated) {
                    Vault.streamDecrypt(source: url, dest: tmp, key: key)
                }.value
                if ok {
                    _ = await vault.addVideo(fileURL: tmp)
                }
                try? FileManager.default.removeItem(at: tmp)
                try? FileManager.default.removeItem(at: url)
            }
        }
    }
}
