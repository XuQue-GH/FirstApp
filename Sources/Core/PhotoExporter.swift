import Foundation
import Photos

/// 把解密后的原件写回系统相册。用 addOnly 权限，只能新增，不会翻用户的相册。
enum PhotoExporter {
    enum Outcome {
        case saved(Int)
        case partial(Int, Int)   // 成功个数、读取失败个数
        case denied
        case empty
        case failed
    }

    private struct BatchResult {
        var saved = 0
        var failed = 0
    }

    static func save(items: [VaultItem], vault: Vault) async -> Outcome {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { return .denied }
        guard !items.isEmpty else { return .empty }

        // 一批 8 个，导完再解下一批，避免整册同时解密把内存顶爆
        var saved = 0
        var failed = 0
        var batch: [VaultItem] = []
        for item in items {
            batch.append(item)
            if batch.count == 8 {
                let result = await write(batch, vault: vault)
                saved += result.saved
                failed += result.failed
                batch.removeAll(keepingCapacity: true)
            }
        }
        if !batch.isEmpty {
            let result = await write(batch, vault: vault)
            saved += result.saved
            failed += result.failed
        }

        if saved == 0 { return failed > 0 ? .failed : .empty }
        return failed > 0 ? .partial(saved, failed) : .saved(saved)
    }

    private static func write(_ items: [VaultItem], vault: Vault) async -> BatchResult {
        var result = BatchResult()
        var photos: [Data] = []
        var videos: [URL] = []

        // 先把视频落到临时文件，再一次性提交，避免在 performChanges 里做磁盘写入
        for item in items {
            guard let plain = vault.plaintext(for: item) else {
                result.failed += 1
                continue
            }
            if item.kind == "video" {
                let url = FileManager.default.temporaryDirectory
                    .appendingPathComponent("export-\(UUID().uuidString).mp4")
                do {
                    try plain.write(to: url)
                    videos.append(url)
                } catch {
                    result.failed += 1
                }
            } else {
                photos.append(plain)
            }
        }

        let photoCount = photos.count
        let videoURLs = videos
        guard photoCount + videoURLs.count > 0 else { return result }

        let ok: Bool = await withCheckedContinuation { continuation in
            PHPhotoLibrary.shared().performChanges {
                for data in photos {
                    PHAssetCreationRequest.forAsset()
                        .addResource(with: .photo, data: data, options: nil)
                }
                for url in videoURLs {
                    let options = PHAssetResourceCreationOptions()
                    options.originalFilename = "PrivateAlbum-\(url.lastPathComponent)"
                    PHAssetCreationRequest.forAsset()
                        .addResource(with: .video, fileURL: url, options: options)
                }
            } completionHandler: { success, _ in
                continuation.resume(returning: success)
            }
        }

        videoURLs.forEach { try? FileManager.default.removeItem(at: $0) }
        if ok {
            result.saved += photoCount + videoURLs.count
        } else {
            result.failed += photoCount + videoURLs.count
        }
        return result
    }

    static func message(_ outcome: Outcome) -> String {
        switch outcome {
        case .saved(let n): return "已保存 \(n) 个到系统相册"
        case .partial(let n, let bad): return "已保存 \(n) 个，\(bad) 个读取失败（原文件可能损坏）"
        case .denied: return "没有相册权限，去设置里打开「添加照片」"
        case .empty: return "没有可导出的内容"
        case .failed: return "保存失败：文件读不出来，或者空间不足"
        }
    }
}
