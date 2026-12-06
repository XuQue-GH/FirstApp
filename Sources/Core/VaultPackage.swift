import Foundation
import CryptoKit

/// `.vault` 加密包：整包用「导出密码」派生的密钥加密，与当前手机的保险箱密钥无关。
/// 换手机、改过密码都能导回去，只要记得导出时设的那个密码。
///
/// 布局（全部大端）：
///   magic "PVLT1" | version u8 | salt[16] | iterations u32 | headerLen u32 | sealedHeader | sealedBlobs...
/// header 里带每个条目的字节数，导入时按长度切块，不会把整包读进内存。
enum VaultPackage {
    static let magic: [UInt8] = Array("PVLT1".utf8)
    static let version: UInt8 = 1

    struct Entry: Codable {
        var id: String
        var albumId: String
        var kind: String
        var createdAt: Date
        var bytes: Int
        var hash: String?
        var duration: Double?
    }

    struct Header: Codable {
        var version: Int
        var createdAt: Date
        var albums: [Album]
        var entries: [Entry]
    }

    struct PackageError: LocalizedError {
        var errorDescription: String? { "这个加密包读不了，可能密码不对或文件损坏" }
    }

    // MARK: 导出

    /// 先写 body、再拼头，避免整包塞进内存；某条目坏了也不会让后面的错位
    static func write(vault: Vault, password: String, to url: URL) throws {
        let salt = VaultCrypto.randomBytes(16)
        let iterations = KDF.iterations
        let key = KDF.derive(password: password, salt: salt, iterations: iterations)
        let fm = FileManager.default

        let bodyURL = url.appendingPathExtension("body")
        try? fm.removeItem(at: bodyURL)
        guard fm.createFile(atPath: bodyURL.path, contents: nil),
              let bodyHandle = try? FileHandle(forWritingTo: bodyURL) else {
            throw PackageError()
        }

        var entries: [Entry] = []
        for item in vault.items {
            guard let plain = vault.plaintext(for: item) else { continue }
            let sealed = VaultCrypto.encrypt(plain, key: key)
            guard !sealed.isEmpty else { continue }
            try bodyHandle.write(contentsOf: sealed)
            entries.append(Entry(id: item.id, albumId: item.albumId, kind: item.kind,
                                 createdAt: item.createdAt, bytes: plain.count,
                                 hash: item.hash ?? Vault.sha256(plain), duration: item.duration))
        }
        try? bodyHandle.close()

        let header = Header(version: 1, createdAt: Date(), albums: vault.albums, entries: entries)
        let json = try JSONEncoder().encode(header)
        let sealedHeader = VaultCrypto.encrypt(json, key: key)
        guard !sealedHeader.isEmpty else { throw PackageError() }

        try? fm.removeItem(at: url)
        guard fm.createFile(atPath: url.path, contents: nil),
              let out = try? FileHandle(forWritingTo: url) else {
            throw PackageError()
        }
        defer { try? out.close() }

        var head = Data(magic)
        head.append(version)
        head.append(salt)
        head.append(contentsOf: withUnsafeBytes(of: UInt32(iterations).bigEndian) { Array($0) })
        head.append(contentsOf: withUnsafeBytes(of: UInt32(sealedHeader.count).bigEndian) { Array($0) })
        head.append(sealedHeader)
        try out.write(contentsOf: head)

        if let reader = try? FileHandle(forReadingFrom: bodyURL) {
            while let chunk = try? reader.read(upToCount: 1 << 20), !chunk.isEmpty {
                try out.write(contentsOf: chunk)
            }
            try? reader.close()
        }
        try? fm.removeItem(at: bodyURL)
    }

    // MARK: 读取头

    struct Opened {
        var header: Header
        var password: String
        var fileURL: URL
    }

    static func open(url: URL, password: String) throws -> Opened {
        guard let handle = try? FileHandle(forReadingFrom: url) else { throw PackageError() }
        defer { try? handle.close() }

        guard let head = try handle.read(upToCount: 5 + 1 + 16 + 4 + 4),
              head.count == 30,
              Array(head[0..<5]) == magic else { throw PackageError() }

        let salt = head.subdata(in: 6..<22)
        let iterations = Int(readU32(head, at: 22))
        let headerLen = Int(readU32(head, at: 26))
        guard iterations > 0, headerLen > 0, headerLen < 64 * 1024 * 1024 else { throw PackageError() }

        guard let sealedHeader = try handle.read(upToCount: headerLen), sealedHeader.count == headerLen else {
            throw PackageError()
        }
        let key = KDF.derive(password: password, salt: salt, iterations: iterations)
        guard let json = VaultCrypto.decrypt(sealedHeader, key: key),
              let header = try? JSONDecoder().decode(Header.self, from: json) else {
            throw PackageError()
        }
        return Opened(header: header, password: password, fileURL: url)
    }

    // MARK: 导入

    struct ImportResult {
        var added = 0
        var duplicated = 0
        var failed = 0
    }

    /// 合并导入：同哈希跳过，新建缺少的相册
    static func merge(url: URL, password: String, into vault: Vault) async throws -> ImportResult {
        guard let handle = try? FileHandle(forReadingFrom: url) else { throw PackageError() }
        var packageKey = SymmetricKey(size: .bits256)
        var header = Header(version: 1, createdAt: Date(), albums: [], entries: [])
        var bodyOffset: UInt64 = 0

        defer { try? handle.close() }
        do {
            guard let head = try handle.read(upToCount: 30), head.count == 30 else { throw PackageError() }
            let salt = head.subdata(in: 6..<22)
            let iterations = Int(readU32(head, at: 22))
            let headerLen = Int(readU32(head, at: 26))
            guard iterations > 0, headerLen > 0, headerLen < 64 * 1024 * 1024 else { throw PackageError() }
            guard let sealedHeader = try handle.read(upToCount: headerLen), sealedHeader.count == headerLen else {
                throw PackageError()
            }
            // 派生一次就够，每条再派生会把导入拖成几十秒
            packageKey = KDF.derive(password: password, salt: salt, iterations: iterations)
            guard let json = VaultCrypto.decrypt(sealedHeader, key: packageKey),
                  let decoded = try? JSONDecoder().decode(Header.self, from: json) else {
                throw PackageError()
            }
            header = decoded
            bodyOffset = 30 + UInt64(headerLen)
        } catch {
            throw PackageError()
        }

        var result = ImportResult()
        var usedHashes = vault.knownHashes
        vault.beginBatch()
        defer { vault.endBatch() }

        for entry in header.entries {
            let expect = entry.bytes + 28
            let plain: Data? = {
                do {
                    try handle.seek(toOffset: bodyOffset)
                    guard let cipher = try handle.read(upToCount: expect), cipher.count == expect else { return nil }
                    return VaultCrypto.decrypt(cipher, key: packageKey)
                } catch {
                    return nil
                }
            }()
            bodyOffset += UInt64(expect)

            guard let plain else {
                result.failed += 1
                continue
            }
            let hash = Vault.sha256(plain)
            if usedHashes.contains(hash) {
                result.duplicated += 1
                continue
            }
            let albumId = vault.ensureAlbum(named: entry.albumId, from: header.albums)
            if result.added % 4 == 0 { await Task.yield() }
            if entry.kind == "video" {
                if vault.importRawData(plain, kind: "video", albumId: albumId,
                                       createdAt: entry.createdAt, hash: hash,
                                       duration: entry.duration) != nil {
                    usedHashes.insert(hash)
                    result.added += 1
                } else {
                    result.failed += 1
                }
            } else {
                if vault.importRawData(plain, kind: "photo", albumId: albumId,
                                       createdAt: entry.createdAt, hash: hash,
                                       duration: nil) != nil {
                    usedHashes.insert(hash)
                    result.added += 1
                } else {
                    result.failed += 1
                }
            }
        }
        return result
    }

    // MARK: 小工具

    private static func readU32(_ data: Data, at offset: Int) -> UInt32 {
        guard data.count >= offset + 4 else { return 0 }
        let b = [UInt8](data[offset..<(offset + 4)])
        return (UInt32(b[0]) << 24) | (UInt32(b[1]) << 16) | (UInt32(b[2]) << 8) | UInt32(b[3])
    }
}
