import Foundation
import Photos

/// 把解密后的原件写回系统相册。用 addOnly 权限，只能新增，不会翻用户的相册。
enum PhotoExporter {
    enum Outcome {
        case saved(Int)
        case denied
        case empty
        case failed
    }

    static func save(items: [VaultItem], vault: Vault) async -> Outcome {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { return .denied }

        var payloads: [(Data, Bool)] = []
        for item in items {
            guard let plain = vault.plaintext(for: item) else { continue }
            payloads.append((plain, item.kind == "video"))
        }
        guard !payloads.isEmpty else { return .empty }

        var tempFiles: [URL] = []
        let ok: Bool = await withCheckedContinuation { continuation in
            PHPhotoLibrary.shared().performChanges {
                for (data, isVideo) in payloads {
                    let request = PHAssetCreationRequest.forAsset()
                    if isVideo {
                        let url = FileManager.default.temporaryDirectory
                            .appendingPathComponent("export-\(UUID().uuidString).mov")
                        try? data.write(to: url)
                        tempFiles.append(url)
                        request.addResource(with: .video, fileURL: url, options: nil)
                    } else {
                        request.addResource(with: .photo, data: data, options: nil)
                    }
                }
            } completionHandler: { success, _ in
                continuation.resume(returning: success)
            }
        }
        tempFiles.forEach { try? FileManager.default.removeItem(at: $0) }
        return ok ? .saved(payloads.count) : .failed
    }

    static func message(_ outcome: Outcome) -> String {
        switch outcome {
        case .saved(let n): return "已保存 \(n) 个到系统相册"
        case .denied: return "没有相册权限，去设置里打开「添加照片」"
        case .empty: return "没有可导出的内容"
        case .failed: return "保存失败，可能空间不足"
        }
    }
}
