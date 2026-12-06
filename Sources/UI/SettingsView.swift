import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct SettingsView: View {
    @EnvironmentObject private var app: AppState
    @ObservedObject var vault: Vault

    @State private var showChangePin = false
    @State private var showDecoyPin = false
    @State private var recoveryCode: String?
    @State private var showRecoverySheet = false
    @State private var showRemoveDecoy = false
    @State private var showIntruders = false
    @ObservedObject private var intruders = IntruderStore.shared

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("自动上锁", selection: Binding(
                        get: { app.autoLockSeconds },
                        set: { app.setAutoLock($0) }
                    )) {
                        Text("10 秒").tag(10.0)
                        Text("20 秒").tag(20.0)
                        Text("30 秒").tag(30.0)
                    }
                    Text("切到后台立刻盖上计算器，离开超过这个时间回来就上锁。")
                        .font(.system(size: 12))
                        .foregroundColor(Theme.textDim)
                        .listRowBackground(Color(white: 0.07))
                } header: {
                    Text("防偷看")
                }
                .listRowBackground(Color(white: 0.07))

                Section {
                    Toggle("输错密码时抓拍", isOn: Binding(
                        get: { app.captureIntruder },
                        set: { app.setCaptureIntruder($0) }
                    ))
                    Button {
                        showIntruders = true
                    } label: {
                        HStack {
                            Text("闯入者记录").foregroundColor(.white)
                            Spacer()
                            Text("\(intruders.items.count) 张").foregroundColor(Theme.textDim)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(Theme.textDim)
                        }
                    }
                    Text("输错一次就抓一张，存在独立的加密目录里，不用解锁也能写。")
                        .font(.system(size: 12))
                        .foregroundColor(Theme.textDim)
                } header: {
                    Text("闯入者")
                }
                .listRowBackground(Color(white: 0.07))

                Section {
                    Button("修改 6 位密码") { showChangePin = true }
                    if app.vaultMode == .real {
                        if app.hasDecoy {
                            Button("修改假密码") { showDecoyPin = true }
                            Button("关闭第二空间", role: .destructive) { showRemoveDecoy = true }
                        } else {
                            Button("设置假密码") { showDecoyPin = true }
                        }
                    }
                    Button("重新生成恢复码") {
                        recoveryCode = app.regenerateRecoveryCode()
                        showRecoverySheet = true
                    }
                } header: {
                    Text("密码")
                } footer: {
                    Text("假密码进去是另一套空相册，看不到这里的照片。")
                        .font(.system(size: 12))
                }
                .listRowBackground(Color(white: 0.07))

                Section {
                    HStack {
                        Text("已加密照片")
                        Spacer()
                        Text("\(vault.liveItems.count) 张").foregroundColor(Theme.textDim)
                    }
                    HStack {
                        Text("占用空间")
                        Spacer()
                        Text(vault.totalSizeText).foregroundColor(Theme.textDim)
                    }
                } header: {
                    Text("存储")
                }
                .listRowBackground(Color(white: 0.07))

                Section {
                    Button {
                        app.lock()
                    } label: {
                        Text("立即上锁").foregroundColor(Theme.blue)
                    }
                    HStack {
                        Text("当前空间")
                        Spacer()
                        Text(app.vaultMode == .real ? "主空间" : "第二空间")
                            .foregroundColor(Theme.textDim)
                    }
                    HStack {
                        Text("版本")
                        Spacer()
                        Text("0.1 · PrivateAlbum").foregroundColor(Theme.textDim)
                    }
                } header: {
                    Text("其它")
                } footer: {
                    Text("照片以 AES-256-GCM 单独加密存放，密钥由 6 位密码派生，只在本机。\n全部离线，不联网。")
                        .font(.system(size: 12))
                }
                .listRowBackground(Color(white: 0.07))
            }
            .scrollContentBackground(.hidden)
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.large)
            .sheet(isPresented: $showChangePin) {
                ChangePinView()
            }
            .sheet(isPresented: $showDecoyPin) {
                SetDecoyPinView()
            }
            .sheet(isPresented: $showIntruders) {
                IntruderGridView()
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
        }
        .preferredColorScheme(.dark)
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
                Color.black.ignoresSafeArea()
                VStack(spacing: 26) {
                    Text(title)
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundColor(.white)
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
        .preferredColorScheme(.dark)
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
                Color.black.ignoresSafeArea()
                VStack(spacing: 22) {
                    Text(stage == 0 ? "设置假密码" : "再输一次")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.top, 20)
                    Text("输假密码同样长按「=」进入，只能看到第二空间")
                        .font(.system(size: 13))
                        .foregroundColor(Theme.textDim)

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
        .preferredColorScheme(.dark)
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
                Color.black.ignoresSafeArea()
                VStack(spacing: 20) {
                    Text("新的恢复码")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundColor(.white)
                    Text("旧恢复码已作废，只显示这一次")
                        .font(.system(size: 13))
                        .foregroundColor(Theme.textDim)

                    Text(code)
                        .font(.system(size: 26, weight: .medium, design: .monospaced))
                        .foregroundColor(.white)
                        .padding(.vertical, 18)
                        .padding(.horizontal, 20)
                        .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.08)))
                        .textSelection(.enabled)

                    HStack(spacing: 12) {
                        Button {
                            UIPasteboard.general.string = code
                            copied = true
                        } label: {
                            Label(copied ? "已拷贝" : "拷贝", systemImage: "doc.on.doc")
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.10)))
                        }
                        Button {
                            showExporter = true
                        } label: {
                            Label("存到文件", systemImage: "folder")
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.10)))
                        }
                    }
                    .foregroundColor(.white)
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
        .preferredColorScheme(.dark)
        .fileExporter(
            isPresented: $showExporter,
            document: PlainTextDocument(text: "私密相册 恢复码\n\n\(code)\n\n区分大小写，请妥善保管。"),
            contentType: .plainText,
            defaultFilename: "私密相册-恢复码"
        ) { _ in }
    }
}
