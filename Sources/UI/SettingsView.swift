import SwiftUI
import UIKit
import UniformTypeIdentifiers
import AVFoundation
import Photos

struct SettingsView: View {
    @EnvironmentObject private var app: AppState
    @ObservedObject var vault: Vault

    @State private var showChangePin = false
    @State private var showDecoyPin = false
    @State private var showDisablePassword = false
    @State private var showSetPassword = false
    @State private var disableFailed = false
    @State private var recoveryCode: String?
    @State private var showRecoverySheet = false
    @State private var showRemoveDecoy = false
    @State private var showIntruders = false
    @State private var showTrash = false
    @ObservedObject private var intruders = IntruderStore.shared
    @State private var showExport = false
    @State private var showImport = false
    @State private var backupTick = 0
    @AppStorage("appearance.mode") private var appearanceMode = "system"
    @AppStorage(TrashRetention.key) private var trashDays = TrashRetention.defaultDays

    var body: some View {
        NavigationStack {
            List {
                passwordSection
                privacySection
                appearanceSection
                storageSection
                permissionsSection
                backupSection
                aboutSection

                // 给悬浮的底部标签栏留出滚动余量，否则最后一段说明文字会被压住
                Section {
                    Color.clear
                        .frame(height: 96)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets())
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.large)
            .sheet(isPresented: $showExport, onDismiss: { backupTick += 1 }) {
                ExportPackageView(vault: vault)
            }
            .sheet(isPresented: $showImport) {
                ImportPackageView(vault: vault)
            }
            .sheet(isPresented: $showChangePin) {
                ChangePinView()
            }
            .sheet(isPresented: $showDecoyPin) {
                SetDecoyPinView()
            }
            .sheet(isPresented: $showSetPassword) {
                SetPasswordView()
            }
            .sheet(isPresented: $showIntruders) {
                IntruderGridView()
            }
            .sheet(isPresented: $showTrash) {
                TrashView(vault: vault)
            }
            .sheet(isPresented: $showRecoverySheet) {
                if let code = recoveryCode {
                    RecoveryCodeSheet(code: code)
                }
            }
            .confirmationDialog("关闭第二空间？", isPresented: $showRemoveDecoy, titleVisibility: .visible) {
                Button("关闭", role: .destructive) {
                    app.removeDecoy()
                }
                Button("取消", role: .cancel) { }
            } message: {
                Text("假密码会失效，第二空间里的照片不会被删除，但需要重新设置假密码才能再进去。")
            }
            .confirmationDialog("关闭密码？", isPresented: $showDisablePassword, titleVisibility: .visible) {
                Button("关闭密码", role: .destructive) {
                    if !app.disablePassword() { disableFailed = true }
                }
                Button("取消", role: .cancel) { }
            } message: {
                Text(app.hasDecoy
                     ? "关闭后打开 App 直接进入主空间，不再验证密码；假密码和第二空间会暂时进不去，里面的照片不会被删除。"
                     : "关闭后打开 App 直接进入私密相册，不再验证密码。照片仍加密，主密钥保存在本机安全存储里。")
            }
            .alert("无法关闭密码", isPresented: $disableFailed) {
                Button("好", role: .cancel) { }
            } message: {
                Text("系统钥匙串写入失败，密码保持开启。请稍后再试。")
            }
        }
    }

    // MARK: 分组

    private var passwordSection: some View {
        Section {
            if app.noPassword {
                Button("设置密码") { showSetPassword = true }
            } else {
                Button("修改 6 位密码") { showChangePin = true }
                if app.vaultMode == .real {
                    if app.hasDecoy {
                        Button("修改假密码") { showDecoyPin = true }
                        Button("关闭第二空间", role: .destructive) { showRemoveDecoy = true }
                    } else {
                        Button("设置假密码") { showDecoyPin = true }
                    }
                    Button("关闭密码", role: .destructive) { showDisablePassword = true }
                }
            }
            Button("重新生成恢复码") {
                recoveryCode = app.regenerateRecoveryCode()
                showRecoverySheet = true
            }
        } header: {
            Text("密码")
        } footer: {
            Text(passwordFooterText)
                .font(.system(size: 12))
        }
    }

    private var passwordFooterText: String {
        if app.noPassword {
            return "已关闭密码：打开 App 直接进入私密相册。照片仍以 AES-256-GCM 加密，主密钥保存在本机安全存储里。"
        }
        if app.vaultMode == .real {
            return "假密码进去是另一套空相册，看不到这里的照片。"
        }
        return "照片以 AES-256-GCM 单独加密存放，密码只在本机校验。"
    }

    private var privacySection: some View {
        Section {
            if app.noPassword {
                Text("已关闭密码，自动上锁和输错录像暂不生效。")
                    .font(.system(size: 13))
                    .foregroundColor(.secondary)
            } else {
                Picker("自动上锁", selection: autoLockBinding) {
                    Text("10 秒").tag(10.0)
                    Text("20 秒").tag(20.0)
                    Text("30 秒").tag(30.0)
                }
                Toggle("输错密码时录像", isOn: captureBinding)
            }
            Button {
                showIntruders = true
            } label: {
                HStack {
                    Text("闯入者记录").foregroundColor(.primary)
                    Spacer()
                    Text("\(intruders.items.count) 条").foregroundColor(.secondary)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.secondary)
                }
            }
        } header: {
            Text("防偷看与闯入者")
        } footer: {
            Text(app.noPassword
                 ? "需要防偷看时，先在「密码」里重新设置密码。"
                 : "切到后台立刻盖上计算器，离开超过设定时间回来就上锁。输错一次录一段 9 秒短片（带声音），存在独立的加密目录里，不用解锁也能写。")
                .font(.system(size: 12))
        }
    }

    private var appearanceSection: some View {
        Section {
            Picker("外观", selection: $appearanceMode) {
                Text("跟随系统").tag("system")
                Text("浅色").tag("light")
                Text("深色").tag("dark")
            }
            .pickerStyle(.segmented)
        } header: {
            Text("外观")
        } footer: {
            Text("跟随系统最不容易露馅。手动固定后，计算器会在手机的浅色模式里显示深色，旁人一看就不对。")
                .font(.system(size: 12))
        }
    }

    private var storageSection: some View {
        Section {
            HStack {
                Text("已加密照片")
                Spacer()
                Text("\(vault.liveItems.count) 张").foregroundColor(.secondary)
            }
            HStack {
                Text("占用空间")
                Spacer()
                Text(vault.totalSizeText).foregroundColor(.secondary)
            }
            ForEach(vault.albums) { album in
                HStack {
                    Text(album.name)
                    Spacer()
                    Text(vault.sizeText(for: album.id)).foregroundColor(.secondary)
                }
                .font(.system(size: 14))
            }
            Picker("自动清理", selection: trashBinding) {
                Text("7 天").tag(7)
                Text("14 天").tag(14)
                Text("30 天").tag(30)
                Text("无限制").tag(0)
            }
            .pickerStyle(.segmented)
            Button {
                showTrash = true
            } label: {
                HStack {
                    Text("回收站").foregroundColor(.primary)
                    Spacer()
                    Text("\(vault.trashedItems.count) 张").foregroundColor(.secondary)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.secondary)
                }
            }
        } header: {
            Text("存储与回收站")
        } footer: {
            Text(trashDays == 0
                 ? "回收站里的也算在占用里；当前不自动清理，需要手动清空。"
                 : "回收站里的也算在占用里，超过 \(trashDays) 天自动清掉，也可以随时手动清空。")
                .font(.system(size: 12))
        }
    }

    private var permissionsSection: some View {
        Section {
            PermissionRow(kind: .camera)
            PermissionRow(kind: .microphone)
            PermissionRow(kind: .photos)
        } header: {
            Text("权限管理")
        } footer: {
            Text("相机和麦克风用于输错密码时的闯入者录像；相册权限只在删除或导出系统相册原图时才会用到。被拒绝后只能在系统设置里改，App 内不会再弹窗。")
                .font(.system(size: 12))
        }
    }

    private var backupSection: some View {
        Section {
            Button("导出加密包") { showExport = true }
            Button("导入加密包") { showImport = true }
            HStack {
                Text("上次备份")
                Spacer()
                Text(BackupState.summary(for: vault.mode)).foregroundColor(.secondary)
            }
            .id(backupTick)
        } header: {
            Text("备份与迁移")
        } footer: {
            Text("整库打成一个 .vault 文件，换手机、重装都能导回来。里面同样加密。")
                .font(.system(size: 12))
        }
    }

    private var aboutSection: some View {
        Section {
            // 主空间保留这一行；第二空间不显示，避免一眼看出还有另一个空间
            if app.vaultMode == .real {
                HStack {
                    Text("当前空间")
                    Spacer()
                    Text("主空间")
                        .foregroundColor(.secondary)
                }
            }
            HStack {
                Text("版本")
                Spacer()
                Text("\(Bundle.main.shortVersion) · PrivateAlbum").foregroundColor(.secondary)
            }
            HStack {
                Text("内部版本")
                Spacer()
                Text(Bundle.main.buildVersion).foregroundColor(.secondary)
            }
        } header: {
            Text("关于")
        } footer: {
            Text("照片以 AES-256-GCM 单独加密存放，密钥由 6 位密码派生，只在本机。\n全部离线，不联网。")
                .font(.system(size: 12))
        }
    }

    // MARK: 绑定

    private var autoLockBinding: Binding<Double> {
        Binding(get: { app.autoLockSeconds }, set: { app.setAutoLock($0) })
    }

    private var captureBinding: Binding<Bool> {
        Binding(get: { app.captureIntruder }, set: { app.setCaptureIntruder($0) })
    }

    private var trashBinding: Binding<Int> {
        Binding(get: { trashDays }, set: { days in
            trashDays = days
            vault.purgeExpiredTrash()
        })
    }
}

// MARK: - 修改密码

struct ChangePinView: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var stage = 0          // 0 当前密码 1 新密码 2 确认
    @State private var input = ""
    @State private var currentPin = ""
    @State private var newPin = ""
    @State private var errorText = ""

    private var title: String {
        switch stage {
        case 0: return "输入当前密码"
        case 1: return "设置新密码"
        default: return "再输一次"
        }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color(.systemBackground).ignoresSafeArea()
                VStack(spacing: 26) {
                    Text(title)
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundColor(.primary)
                        .padding(.top, 20)

                    PinPad(value: $input, length: 6) { advance() }

                    if !errorText.isEmpty {
                        Text(errorText).foregroundColor(.red).font(.system(size: 14))
                    }
                    Spacer()
                }
            }
            .navigationTitle("修改密码")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }

    private func advance() {
        switch stage {
        case 0:
            if app.verifyCurrentPassword(input) {
                currentPin = input
                input = ""
                stage = 1
                errorText = ""
            } else {
                errorText = "当前密码不对"
                input = ""
            }
        case 1:
            newPin = input
            input = ""
            stage = 2
            errorText = ""
        default:
            if input == newPin {
                if app.changePassword(current: currentPin, new: newPin) {
                    dismiss()
                } else {
                    errorText = "修改失败，请重试"
                    input = ""
                    stage = 0
                }
            } else {
                errorText = "两次不一致，重新设置"
                input = ""
                newPin = ""
                stage = 1
            }
        }
    }
}

// MARK: - 设置假密码

struct SetDecoyPinView: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var input = ""
    @State private var confirmInput = ""
    @State private var first = ""
    @State private var stage = 0
    @State private var errorText = ""

    var body: some View {
        NavigationStack {
            ZStack {
                Color(.systemBackground).ignoresSafeArea()
                VStack(spacing: 22) {
                    Text(stage == 0 ? "设置假密码" : "再输一次")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundColor(.primary)
                        .padding(.top, 20)
                    Text("输假密码同样长按「=」进入，只能看到第二空间")
                        .font(.system(size: 13))
                        .foregroundColor(.secondary)

                    PinPad(value: stage == 0 ? $input : $confirmInput, length: 6) { advance() }

                    if !errorText.isEmpty {
                        Text(errorText).foregroundColor(.red).font(.system(size: 14))
                    }
                    Spacer()
                }
            }
            .navigationTitle("第二空间")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }

    private func advance() {
        if stage == 0 {
            first = input
            confirmInput = ""
            stage = 1
            errorText = ""
        } else {
            if confirmInput != first {
                errorText = "两次不一致"
                input = ""
                confirmInput = ""
                stage = 0
                return
            }
            if app.setDecoyPassword(first) {
                dismiss()
            } else {
                errorText = "不能和主密码相同"
                input = ""
                confirmInput = ""
                stage = 0
            }
        }
    }
}

// MARK: - 恢复码展示

struct RecoveryCodeSheet: View {
    @Environment(\.dismiss) private var dismiss
    let code: String
    @State private var copied = false
    @State private var showExporter = false

    var body: some View {
        NavigationStack {
            ZStack {
                Color(.systemBackground).ignoresSafeArea()
                VStack(spacing: 20) {
                    Text("新的恢复码")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundColor(.primary)
                    Text("旧恢复码已作废，只显示这一次")
                        .font(.system(size: 13))
                        .foregroundColor(.secondary)

                    Text(code)
                        .font(.system(size: 26, weight: .medium, design: .monospaced))
                        .foregroundColor(.primary)
                        .padding(.vertical, 18)
                        .padding(.horizontal, 20)
                        .background(RoundedRectangle(cornerRadius: 14).fill(Color(.secondarySystemBackground)))
                        .textSelection(.enabled)

                    HStack(spacing: 12) {
                        Button {
                            UIPasteboard.general.string = code
                            copied = true
                        } label: {
                            Label(copied ? "已拷贝" : "拷贝", systemImage: "doc.on.doc")
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(RoundedRectangle(cornerRadius: 12).fill(Color(.tertiarySystemBackground)))
                        }
                        Button {
                            showExporter = true
                        } label: {
                            Label("存到文件", systemImage: "folder")
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(RoundedRectangle(cornerRadius: 12).fill(Color(.tertiarySystemBackground)))
                        }
                    }
                    .foregroundColor(.primary)
                    .padding(.horizontal, 26)

                    Spacer()
                }
                .padding(.top, 20)
            }
            .navigationTitle("恢复码")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .fileExporter(
            isPresented: $showExporter,
            document: PlainTextDocument(text: "私密相册 恢复码\n\n\(code)\n\n区分大小写，请妥善保管。"),
            contentType: .plainText,
            defaultFilename: "私密相册-恢复码"
        ) { _ in }
    }
}


extension Bundle {
    var shortVersion: String {
        object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
    }
    var buildVersion: String {
        object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
    }
}

// MARK: - 权限管理

struct PermissionRow: View {
    enum Kind {
        case camera, microphone, photos

        var title: String {
            switch self {
            case .camera: return "相机"
            case .microphone: return "麦克风"
            case .photos: return "相册"
            }
        }

        var icon: String {
            switch self {
            case .camera: return "camera"
            case .microphone: return "mic"
            case .photos: return "photo.on.rectangle"
            }
        }
    }

    enum AccessState { case allowed, denied, askable }

    let kind: Kind

    @Environment(\.scenePhase) private var scenePhase
    @State private var state: AccessState = .askable

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: kind.icon)
                .font(.system(size: 15))
                .foregroundColor(.secondary)
                .frame(width: 22)
            Text(kind.title)
            Spacer()
            Text(statusText)
                .font(.system(size: 13))
                .foregroundColor(.secondary)
            switch state {
            case .askable:
                Button("请求") { request() }
                    .font(.system(size: 13))
                    .buttonStyle(.borderless)
            case .denied:
                Button("去设置") { openSettings() }
                    .font(.system(size: 13))
                    .buttonStyle(.borderless)
            case .allowed:
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 14))
                    .foregroundColor(.green)
            }
        }
        .onAppear { refresh() }
        .onChange(of: scenePhase) { _ in refresh() }
    }

    private var statusText: String {
        switch state {
        case .allowed: return "已允许"
        case .denied: return "未允许"
        case .askable: return "未询问"
        }
    }

    private func refresh() {
        switch kind {
        case .camera:
            switch AVCaptureDevice.authorizationStatus(for: .video) {
            case .authorized: state = .allowed
            case .notDetermined: state = .askable
            default: state = .denied
            }
        case .microphone:
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .authorized: state = .allowed
            case .notDetermined: state = .askable
            default: state = .denied
            }
        case .photos:
            switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
            case .authorized, .limited: state = .allowed
            case .notDetermined: state = .askable
            default: state = .denied
            }
        }
    }

    private func request() {
        switch kind {
        case .camera:
            AVCaptureDevice.requestAccess(for: .video) { _ in
                DispatchQueue.main.async { refresh() }
            }
        case .microphone:
            AVCaptureDevice.requestAccess(for: .audio) { _ in
                DispatchQueue.main.async { refresh() }
            }
        case .photos:
            PHPhotoLibrary.requestAuthorization(for: .readWrite) { _ in
                DispatchQueue.main.async { refresh() }
            }
        }
    }

    private func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}


// MARK: - 关闭密码后重新设置

struct SetPasswordView: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var input = ""
    @State private var confirmInput = ""
    @State private var first = ""
    @State private var stage = 0
    @State private var errorText = ""

    var body: some View {
        NavigationStack {
            ZStack {
                Color(.systemBackground).ignoresSafeArea()
                VStack(spacing: 22) {
                    Text(stage == 0 ? "设置密码" : "再输一次")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundColor(.primary)
                        .padding(.top, 20)
                    Text("设置后，打开 App 需要输入这个 6 位密码。")
                        .font(.system(size: 13))
                        .foregroundColor(.secondary)

                    PinPad(value: stage == 0 ? $input : $confirmInput, length: 6) { advance() }

                    if !errorText.isEmpty {
                        Text(errorText).foregroundColor(.red).font(.system(size: 14))
                    }
                    Spacer()
                }
            }
            .navigationTitle("设置密码")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }

    private func advance() {
        if stage == 0 {
            first = input
            confirmInput = ""
            stage = 1
            errorText = ""
        } else {
            if confirmInput != first {
                errorText = "两次不一致"
                input = ""
                confirmInput = ""
                stage = 0
                return
            }
            if app.enablePassword(first) {
                dismiss()
            } else {
                errorText = "不能和假密码相同"
                input = ""
                confirmInput = ""
                stage = 0
            }
        }
    }
}
