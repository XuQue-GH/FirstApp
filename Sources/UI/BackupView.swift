import SwiftUI
import UniformTypeIdentifiers

// MARK: - 备份状态

enum BackupState {
    private static let legacyKey = "lastExportAt"

    private static func key(for mode: VaultMode) -> String {
        "lastExportAt.\(mode.rawValue)"
    }

    static func lastExportAt(for mode: VaultMode) -> Date? {
        let defaults = UserDefaults.standard
        if let date = defaults.object(forKey: key(for: mode)) as? Date {
            return date
        }
        // 1.3.11 之前只有一个全局备份时间；升级后归给主空间，不能把主空间的状态弄丢
        if mode == .real, let date = defaults.object(forKey: legacyKey) as? Date {
            defaults.set(date, forKey: key(for: mode))
            return date
        }
        return nil
    }

    static func markExport(for mode: VaultMode) {
        UserDefaults.standard.set(Date(), forKey: key(for: mode))
    }

    static func daysSinceExport(for mode: VaultMode) -> Int? {
        guard let last = lastExportAt(for: mode) else { return nil }
        return Calendar.current.dateComponents([.day], from: last, to: Date()).day
    }

    static func needsReminder(for mode: VaultMode) -> Bool {
        guard let days = daysSinceExport(for: mode) else { return true }
        return days >= 60
    }

    static func summary(for mode: VaultMode) -> String {
        guard let days = daysSinceExport(for: mode) else { return "还没导出过" }
        if days <= 0 { return "今天导出过" }
        return "上次导出：\(days) 天前"
    }

    static func fileName() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmm"
        return "backup-\(f.string(from: Date())).vault"
    }
}

// MARK: - 导出

struct ExportPackageView: View {
    @ObservedObject var vault: Vault
    @Environment(\.dismiss) private var dismiss

    @State private var password = ""
    @State private var confirm = ""
    @State private var working = false
    @State private var packageURL: URL?
    @State private var errorText = ""

    private var passwordOK: Bool {
        password.count >= 6 && password == confirm
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("给加密包设个密码", text: $password)
                    SecureField("再输一次", text: $confirm)
                } footer: {
                    Text("这个密码只用来加密备份文件，可以和开机密码不一样。忘了就再也打不开这个包。")
                }

                Section {
                    if working {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("正在打包 \(vault.liveItems.count) 个文件…")
                                .foregroundColor(.secondary)
                        }
                    } else if let packageURL {
                        ShareLink(item: packageURL) {
                            Label("存储到「文件」或分享", systemImage: "square.and.arrow.up")
                        }
                        Text(packageURL.lastPathComponent)
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    } else {
                        Button("生成加密包") { export() }
                            .disabled(!passwordOK)
                    }
                } footer: {
                    if !passwordOK && password.count > 0 {
                        Text("两次密码不一致，至少 6 位。")
                    } else if let packageURL {
                        Text("包已生成，记得点上面那一行存出去，退出这个页面就删了。")
                    }
                }

                if !errorText.isEmpty {
                    Section {
                        Text(errorText).foregroundColor(.red).font(.footnote)
                    }
                }
            }
            .navigationTitle("导出加密包")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("关闭") { dismiss() }
                }
            }
            .onDisappear {
                if let packageURL { try? FileManager.default.removeItem(at: packageURL) }
            }
        }
    }

    private func export() {
        guard passwordOK else { return }
        working = true
        errorText = ""
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(BackupState.fileName())
        Task { @MainActor in
            let written = await Task.detached(priority: .userInitiated) { () -> Bool in
                do {
                    try VaultPackage.write(vault: vault, password: password, to: url)
                    return true
                } catch {
                    return false
                }
            }.value
            do {
                if !written { throw VaultPackage.PackageError() }
                packageURL = url
                BackupState.markExport(for: vault.mode)
                Haptics.success()
            } catch {
                errorText = "打包失败：可能是空间不够"
                Haptics.error()
            }
            working = false
        }
    }
}

// MARK: - 导入

struct ImportPackageView: View {
    @ObservedObject var vault: Vault
    @Environment(\.dismiss) private var dismiss

    @State private var showPicker = false
    @State private var pickedURL: URL?
    @State private var password = ""
    @State private var working = false
    @State private var resultText: String?
    @State private var errorText = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button {
                        showPicker = true
                    } label: {
                        HStack {
                            Text(pickedURL?.lastPathComponent ?? "选择 .vault 文件")
                                .foregroundColor(pickedURL == nil ? .accentColor : .primary)
                            Spacer()
                            Image(systemName: "folder")
                        }
                    }
                }

                Section {
                    SecureField("导出时设的密码", text: $password)
                }

                Section {
                    if working {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("正在合并…").foregroundColor(.secondary)
                        }
                    } else {
                        Button("开始导入") { runImport() }
                            .disabled(pickedURL == nil || password.isEmpty)
                    }
                } footer: {
                    Text("同一张照片只会留一份；包里没有的相册会新建，同名的会合并进去。")
                }

                if let resultText {
                    Section { Text(resultText) }
                }
                if !errorText.isEmpty {
                    Section { Text(errorText).foregroundColor(.red).font(.footnote) }
                }
            }
            .navigationTitle("导入加密包")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("关闭") { dismiss() }
                }
            }
            .onDisappear {
                if let pickedURL { try? FileManager.default.removeItem(at: pickedURL) }
            }
            .fileImporter(isPresented: $showPicker, allowedContentTypes: [.data], allowsMultipleSelection: false) { result in
                switch result {
                case .success(let urls):
                    guard let url = urls.first else { return }
                    let access = url.startAccessingSecurityScopedResource()
                    let copy = FileManager.default.temporaryDirectory
                        .appendingPathComponent("import-\(UUID().uuidString).vault")
                    try? FileManager.default.copyItem(at: url, to: copy)
                    if access { url.stopAccessingSecurityScopedResource() }
                    pickedURL = copy
                    errorText = ""
                    resultText = nil
                case .failure:
                    errorText = "选文件失败"
                }
            }
        }
    }

    private func runImport() {
        guard let url = pickedURL else { return }
        working = true
        errorText = ""
        resultText = nil
        Task { @MainActor in
            do {
                let result = try await VaultPackage.merge(url: url, password: password, into: vault)
                var parts: [String] = []
                if result.added > 0 { parts.append("新增 \(result.added) 个") }
                if result.duplicated > 0 { parts.append("重复跳过 \(result.duplicated) 个") }
                if result.failed > 0 { parts.append("失败 \(result.failed) 个") }
                resultText = parts.isEmpty ? "包里没有内容" : parts.joined(separator: "，")
                if result.added > 0 { Haptics.success() } else { Haptics.warning() }
            } catch {
                errorText = "打不开：密码不对，或者文件损坏了"
                Haptics.error()
            }
            working = false
        }
    }
}
