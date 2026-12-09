import SwiftUI
import UniformTypeIdentifiers
import UIKit
import CryptoKit

// MARK: - 数字键盘

struct PinPad: View {
    @Binding var value: String
    var length: Int = 6
    var onComplete: (() -> Void)? = nil

    @Environment(\.palette) private var palette

    var body: some View {
        VStack(spacing: 20) {
            HStack(spacing: 16) {
                ForEach(0..<length, id: \.self) { index in
                    Circle()
                        .fill(index < value.count ? palette.text : palette.text.opacity(0.16))
                        .frame(width: 13, height: 13)
                }
            }
            .frame(height: 20)

            VStack(spacing: 16) {
                ForEach(0..<3, id: \.self) { row in
                    HStack(spacing: 24) {
                        ForEach(1..<4, id: \.self) { col in
                            digitKey("\(row * 3 + col)")
                        }
                    }
                }
                HStack(spacing: 24) {
                    Color.clear.frame(width: 76, height: 76)
                    digitKey("0")
                    Button {
                        if !value.isEmpty {
                            Haptics.key()
                            value.removeLast()
                        }
                    } label: {
                        Image(systemName: "delete.left")
                            .font(.system(size: 24))
                            .foregroundColor(palette.text)
                            .frame(width: 76, height: 76)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func digitKey(_ digit: String) -> some View {
        Button {
            guard value.count < length else { return }
            Haptics.key()
            value += digit
            if value.count == length { onComplete?() }
        } label: {
            Text(digit)
                .font(.system(size: 30, weight: .regular))
                .foregroundColor(palette.text)
                .frame(width: 76, height: 76)
                .background(palette.keyNumber)
                .clipShape(Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 首次初始化

struct SetupView: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss

    @State private var step = 0
    @State private var pin = ""
    @State private var confirmPin = ""
    @State private var errorText = ""
    @State private var recoveryCode = ""
    @State private var showExporter = false
    @State private var copied = false
    @State private var editingCode = false

    var body: some View {
        ZStack {
            palette.background.ignoresSafeArea()
            VStack(spacing: 0) {
                HStack {
                    Button("取消") { dismiss() }
                        .foregroundColor(palette.textDim)
                    Spacer()
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)

                Spacer(minLength: 10)

                switch step {
                case 0: pinStep
                case 1: confirmStep
                default: recoveryStep
                }

                Spacer(minLength: 10)
            }
        }
        .fileExporter(
            isPresented: $showExporter,
            document: PlainTextDocument(text: exportText),
            contentType: .plainText,
            defaultFilename: "私密相册-恢复码"
        ) { _ in }
        .sheet(isPresented: $editingCode) {
            RecoveryCodeEditor(code: $recoveryCode)
        }
    }

    private var exportText: String {
        """
        私密相册 恢复码

        \(recoveryCode)

        这串码用来在忘记 6 位密码时找回保险箱。
        区分大小写，请妥善保管，不要和手机放在一起。
        生成时间：\(Date())
        """
    }

    // 第一步：设密码
    private var pinStep: some View {
        VStack(spacing: 26) {
            titleBlock("设置 6 位密码", subtitle: "进入私密相册时输入这 6 位数字，然后长按「=」")
            PinPad(value: $pin, length: 6) {
                step = 1
                confirmPin = ""
                errorText = ""
            }
            if !errorText.isEmpty {
                Text(errorText).foregroundColor(.red).font(.system(size: 14))
            }
        }
    }

    // 第二步：确认
    private var confirmStep: some View {
        VStack(spacing: 26) {
            titleBlock("再输一次", subtitle: "确认刚才那 6 位数字")
            PinPad(value: $confirmPin, length: 6) {
                if confirmPin == pin {
                    recoveryCode = VaultCrypto.newRecoveryCode()
                    step = 2
                    errorText = ""
                    Haptics.success()
                } else {
                    Haptics.error()
                    errorText = "两次输入不一致，重新设置"
                    pin = ""
                    confirmPin = ""
                    step = 0
                }
            }
            if !errorText.isEmpty {
                Text(errorText).foregroundColor(.red).font(.system(size: 14))
            }
        }
    }

    // 第三步：恢复码
    private var recoveryStep: some View {
        VStack(spacing: 22) {
            titleBlock("这是恢复码", subtitle: "忘记密码时唯一能找回的方式，只显示这一次")

            Text(recoveryCode)
                .font(.system(size: 26, weight: .medium, design: .monospaced))
                .foregroundColor(palette.text)
                .padding(.vertical, 18)
                .padding(.horizontal, 20)
                .background(RoundedRectangle(cornerRadius: 14).fill(palette.panel))
                .textSelection(.enabled)

            Button {
                editingCode = true
                Haptics.tap()
            } label: {
                Text("换成自己记得住的")
                    .font(.system(size: 13))
                    .foregroundColor(Theme.blue)
            }

            HStack(spacing: 12) {
                Button {
                    UIPasteboard.general.string = recoveryCode
                    copied = true
                    Haptics.tap()
                } label: {
                    Label(copied ? "已拷贝" : "拷贝", systemImage: "doc.on.doc")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(RoundedRectangle(cornerRadius: 12).fill(palette.panel))
                }
                Button {
                    showExporter = true
                    Haptics.tap()
                } label: {
                    Label("存到文件", systemImage: "folder")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(RoundedRectangle(cornerRadius: 12).fill(palette.panel))
                }
            }
            .foregroundColor(palette.text)
            .padding(.horizontal, 30)

            Text("丢了这串码，密码又想不起来，照片就打不开了。")
                .font(.system(size: 13))
                .foregroundColor(palette.textDim)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 30)

            Button {
                Haptics.success()
                Task { await app.completeSetup(password: pin, recoveryCode: recoveryCode) }
            } label: {
                Text("我保存好了，进入相册")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 15)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Theme.blue))
            }
            .padding(.horizontal, 30)
            .padding(.top, 6)
        }
    }

    private func titleBlock(_ title: String, subtitle: String) -> some View {
        VStack(spacing: 8) {
            Text(title).font(.system(size: 24, weight: .semibold)).foregroundColor(palette.text)
            Text(subtitle)
                .font(.system(size: 14))
                .foregroundColor(palette.textDim)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 30)
        }
    }
}

// MARK: - 恢复密码

struct RecoveryView: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss

    @State private var step = 0
    @State private var code = ""
    @State private var revealed = false
    @State private var pinInput = ""
    @State private var pinStage = 0
    @State private var firstPin = ""
    @State private var errorText = ""
    @State private var recoveredKey: SymmetricKey?
    @State private var recoveredMode: VaultMode = .real
    @State private var failures = 0
    @State private var lockUntil: Date?
    @State private var now = Date()

    private let ticker = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private var lockedRemaining: Int {
        guard let until = lockUntil else { return 0 }
        return max(0, Int(until.timeIntervalSince(now).rounded(.up)))
    }

    var body: some View {
        ZStack {
            palette.background.ignoresSafeArea()
            VStack(spacing: 0) {
                HStack {
                    Button("返回") { dismiss() }
                        .foregroundColor(palette.textDim)
                    Spacer()
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)

                Spacer(minLength: 12)

                if step == 0 { codeStep } else { newPinStep }

                Spacer(minLength: 12)
            }
        }
        .onReceive(ticker) { now = $0 }
    }

    private var codeStep: some View {
        VStack(spacing: 20) {
            VStack(spacing: 8) {
                Text("输入恢复码").font(.system(size: 24, weight: .semibold)).foregroundColor(palette.text)
                Text("区分大小写，注意大小写字母和数字")
                    .font(.system(size: 14))
                    .foregroundColor(palette.textDim)
            }

            HStack(spacing: 8) {
                Group {
                    if revealed {
                        TextField("恢复码", text: $code)
                    } else {
                        SecureField("恢复码", text: $code)
                    }
                }
                .font(.system(size: 18, design: .monospaced))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
                .textContentType(.password)
                .padding(.horizontal, 14)
                .frame(height: 48)
                .background(RoundedRectangle(cornerRadius: 12).fill(palette.panel))
                .foregroundColor(palette.text)

                Button {
                    revealed.toggle()
                } label: {
                    Image(systemName: revealed ? "eye.slash" : "eye")
                        .font(.system(size: 18))
                        .foregroundColor(palette.textDim)
                        .frame(width: 44, height: 48)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 30)

            if !errorText.isEmpty {
                Text(errorText).foregroundColor(.red).font(.system(size: 14))
            }
            if lockedRemaining > 0 {
                Text("输错次数过多，\(lockedRemaining) 秒后再试")
                    .foregroundColor(.orange)
                    .font(.system(size: 14))
            }

            Button {
                verify()
            } label: {
                Text("验证")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 15)
                    .background(RoundedRectangle(cornerRadius: 14)
                        .fill(code.isEmpty || lockedRemaining > 0 ? palette.keyNumber : Theme.blue))
            }
            .padding(.horizontal, 30)
            .disabled(code.isEmpty || lockedRemaining > 0)

            Spacer().frame(height: 20)

            Text("恢复码在设置里生成。没保存过就只能重装 App 了。")
                .font(.system(size: 13))
                .foregroundColor(palette.textDim)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 30)
        }
    }

    private var newPinStep: some View {
        VStack(spacing: 26) {
            VStack(spacing: 8) {
                Text("设置新的 6 位密码").font(.system(size: 24, weight: .semibold)).foregroundColor(palette.text)
                Text(pinStage == 0 ? "输入新密码" : "再输一次确认")
                    .font(.system(size: 14))
                    .foregroundColor(palette.textDim)
            }

            PinPad(value: $pinInput, length: 6) {
                if pinStage == 0 {
                    firstPin = pinInput
                    pinInput = ""
                    pinStage = 1
                    errorText = ""
                } else if pinInput == firstPin {
                    Haptics.success()
                    finish()
                } else {
                    Haptics.error()
                    errorText = "两次输入不一致，重新设置"
                    pinInput = ""
                    firstPin = ""
                    pinStage = 0
                }
            }

            if !errorText.isEmpty {
                Text(errorText).foregroundColor(.red).font(.system(size: 14))
            }
        }
    }

    private func verify() {
        guard lockedRemaining == 0 else { return }
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        if let hit = app.recoverAccount(with: trimmed) {
            Haptics.success()
            recoveredKey = hit.key
            recoveredMode = hit.mode
            errorText = ""
            pinInput = ""
            firstPin = ""
            pinStage = 0
            step = 1
        } else {
            Haptics.error()
            failures += 1
            errorText = "恢复码不对"
            if failures >= 5 {
                lockUntil = Date().addingTimeInterval(30)
                failures = 0
                errorText = "输错次数过多"
            }
        }
    }

    private func finish() {
        guard let key = recoveredKey else { return }
        app.resetPassword(key: key, mode: recoveredMode, new: firstPin)
        dismiss()
        app.unlockWithRecoveredKey(key, mode: recoveredMode)
    }
}

// MARK: - 文本文件

struct PlainTextDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.plainText] }
    var text: String

    init(text: String) {
        self.text = text
    }

    init(configuration: ReadConfiguration) throws {
        if let data = configuration.file.regularFileContents {
            text = String(data: data, encoding: .utf8) ?? ""
        } else {
            text = ""
        }
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

// MARK: - 自定义恢复码

struct RecoveryCodeEditor: View {
    @Binding var code: String
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("6–12 位字母 + 数字", text: $draft)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .font(.system(size: 18, design: .monospaced))
                } footer: {
                    Text("区分大小写，只能用字母和数字，至少要有一个字母和一个数字。")
                }
            }
            .navigationTitle("自定义恢复码")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("用这个") {
                        code = draft
                        dismiss()
                    }
                    .disabled(!VaultCrypto.isValidRecoveryCode(draft))
                }
            }
            .onAppear { draft = code }
        }
    }
}
