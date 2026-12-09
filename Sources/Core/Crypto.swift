import Foundation
import CryptoKit
import Security

// MARK: - 密钥槽

/// 一条“包住数据密钥”的路径（主密码 / 假密码 / 恢复码各一条）
struct KeySlot: Codable {
    var salt: Data
    var iterations: Int
    var wrapped: Data
}

struct VaultHeader: Codable {
    var version: Int
    var real: KeySlot
    var decoy: KeySlot?
    var recovery: KeySlot?
    /// 第二空间自己的恢复码，只包住子密钥，不碰主空间的 recovery 槽
    var decoyRecovery: KeySlot?
    /// 第二空间的数据密钥，用主密钥再包一层，改假密码时不会把里面的照片变成孤儿
    var decoyKeySealed: Data?
}

// MARK: - 密码派生

enum KDF {
    static let iterations = 120_000

    /// PBKDF2-HMAC-SHA256，纯 CryptoKit 实现，不依赖 CommonCrypto
    static func derive(password: String, salt: Data, iterations: Int, length: Int = 32) -> SymmetricKey {
        let pw = SymmetricKey(data: Data(password.utf8))
        var derived = Data()
        var blockIndex: UInt32 = 1
        while derived.count < length {
            var message = salt
            message.append(contentsOf: withUnsafeBytes(of: blockIndex.bigEndian) { Array($0) })
            var u = Data(HMAC<SHA256>.authenticationCode(for: message, using: pw))
            var t = u
            if iterations > 1 {
                for _ in 1..<iterations {
                    u = Data(HMAC<SHA256>.authenticationCode(for: u, using: pw))
                    for i in 0..<t.count {
                        t[i] ^= u[i]
                    }
                }
            }
            derived.append(t)
            blockIndex += 1
        }
        return SymmetricKey(data: derived.prefix(length))
    }
}

// MARK: - 加解密

enum VaultCrypto {
    static func newMasterKey() -> SymmetricKey {
        SymmetricKey(size: .bits256)
    }

    static func randomBytes(_ count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        _ = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        return Data(bytes)
    }

    /// 用密码把数据密钥包起来
    static func wrap(_ key: SymmetricKey, password: String) -> KeySlot {
        let salt = randomBytes(16)
        let kek = KDF.derive(password: password, salt: salt, iterations: KDF.iterations)
        let raw = key.withUnsafeBytes { Data($0) }
        let combined = (try? AES.GCM.seal(raw, using: kek))?.combined ?? Data()
        return KeySlot(salt: salt, iterations: KDF.iterations, wrapped: combined)
    }

    /// 尝试解包；密码不对返回 nil
    static func unwrap(_ slot: KeySlot, password: String) -> SymmetricKey? {
        let kek = KDF.derive(password: password, salt: slot.salt, iterations: slot.iterations)
        guard let box = try? AES.GCM.SealedBox(combined: slot.wrapped),
              let raw = try? AES.GCM.open(box, using: kek),
              raw.count == 32 else {
            return nil
        }
        return SymmetricKey(data: raw)
    }

    static func encrypt(_ plain: Data, key: SymmetricKey) -> Data {
        guard let box = try? AES.GCM.seal(plain, using: key), let combined = box.combined else {
            return Data()
        }
        return combined
    }

    static func decrypt(_ cipher: Data, key: SymmetricKey) -> Data? {
        guard let box = try? AES.GCM.SealedBox(combined: cipher) else { return nil }
        return try? AES.GCM.open(box, using: key)
    }

    /// 恢复码规则：6–12 位，必须有字母和数字，区分大小写
    static func isValidRecoveryCode(_ code: String) -> Bool {
        guard (6...12).contains(code.count) else { return false }
        var hasLetter = false
        var hasDigit = false
        for ch in code {
            guard ch.isASCII else { return false }
            if ch.isLetter { hasLetter = true }
            else if ch.isNumber { hasDigit = true }
            else { return false }
        }
        return hasLetter && hasDigit
    }

    /// 12 位恢复码：大小写字母 + 数字，去掉 0/O/1/l/I
    static func newRecoveryCode() -> String {
        let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789")
        var out = ""
        for _ in 0..<12 {
            let idx = Int(randomBytes(1)[0]) % alphabet.count
            out.append(alphabet[idx])
        }
        return out
    }
}

// MARK: - 钥匙串（失败时回落文件）

enum Keychain {
    private static let service = "com.personal.privatealbum"

    @discardableResult
    static func save(_ data: Data, account: String) -> Bool {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    static func get(_ account: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess else { return nil }
        return out as? Data
    }

    static func delete(_ account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}

// MARK: - 关闭密码（免密模式）

/// 关闭密码后，主密钥存在本机安全存储里（钥匙串优先，写不进去就落受保护的文件），启动直接取出来开库。
/// 照片本身仍是加密的，只是不再用 6 位密码派生密钥。
struct NoPassRecord: Codable {
    var key: Data
    var verifier: Data
    var headerFingerprint: String
}

enum NoPassStore {
    static let account = "vault.nopass"
    static let marker = Data("PrivateAlbum.noPassword.v1".utf8)

    private static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PrivateAlbum", isDirectory: true)
    }

    private static var fileURL: URL { directory.appendingPathComponent("nopass.key") }

    static func load(matching slot: KeySlot? = nil) -> NoPassRecord? {
        var records: [NoPassRecord] = []
        if let data = Keychain.get(account),
           let record = try? JSONDecoder().decode(NoPassRecord.self, from: data) {
            records.append(record)
        }
        if let data = try? Data(contentsOf: fileURL),
           let record = try? JSONDecoder().decode(NoPassRecord.self, from: data) {
            records.append(record)
        }
        if let slot {
            // 两处都可能有旧记录，只认和当前头部对得上的那条
            return records.first { $0.headerFingerprint == fingerprint(slot) }
        }
        return records.first
    }

    /// 钥匙串优先；TrollStore 环境下钥匙串没权限时，用受文件保护加密的本地文件兜底。
    /// 两边都写不进去才拒绝关闭密码，否则重启就取不回密钥。
    static func save(key: SymmetricKey, header: VaultHeader) -> Bool {
        let raw = key.withUnsafeBytes { Data($0) }
        let verifier = VaultCrypto.encrypt(marker, key: key)
        guard raw.count == 32, !verifier.isEmpty else { return false }
        let record = NoPassRecord(
            key: raw,
            verifier: verifier,
            headerFingerprint: fingerprint(header.real)
        )
        guard let data = try? JSONEncoder().encode(record) else { return false }

        let keychainOK = Keychain.save(data, account: account)
        var fileOK = false
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: fileURL, options: [.atomic, .completeFileProtection])
            fileOK = true
        } catch {
            fileOK = false
        }
        return keychainOK || fileOK
    }

    static func clear() {
        Keychain.delete(account)
        try? FileManager.default.removeItem(at: fileURL)
    }

    static func fingerprint(_ slot: KeySlot) -> String {
        var data = slot.salt
        data.append(slot.wrapped)
        return Vault.sha256(data)
    }
}

// MARK: - 头部存储

final class VaultHeaderStore {
    static let shared = VaultHeaderStore()
    private let fm = FileManager.default
    private let account = "vault.header"

    var directory: URL {
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("PrivateAlbum", isDirectory: true)
    }

    private var fileURL: URL { directory.appendingPathComponent("vault.header") }

    func load() -> VaultHeader? {
        if let data = Keychain.get(account),
           let header = try? JSONDecoder().decode(VaultHeader.self, from: data) {
            return header
        }
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        return try? JSONDecoder().decode(VaultHeader.self, from: data)
    }

    func save(_ header: VaultHeader) {
        guard let data = try? JSONEncoder().encode(header) else { return }
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: [.atomic, .completeFileProtection])
        // 钥匙串能写就写，写不进去也不影响（文件里那份同样是被密码包过的）
        Keychain.save(data, account: account)
        excludeFromBackup(directory)
    }

    func excludeFromBackup(_ url: URL) {
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var target = url
        try? target.setResourceValues(values)
    }
}
