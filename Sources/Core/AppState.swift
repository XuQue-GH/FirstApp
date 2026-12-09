import Foundation
import SwiftUI
import UIKit
import CryptoKit
import AVFoundation

enum VaultMode: String {
    case real
    case decoy
}

enum Stage: Equatable {
    case calculator
    case unlocked
}

@MainActor
final class AppState: ObservableObject {
    @Published var stage: Stage = .calculator
    @Published var obscured = false
    private var systemUIDepth = 0
    @Published var showingSetup = false
    @Published var showingRecovery = false
    @Published var showingCapture = false
    @Published var vault: Vault?
    @Published var vaultMode: VaultMode = .real
    /// 关闭密码：启动直接进相册，密钥从本机钥匙串取
    @Published var noPassword = false
    /// 相册根视图的重建计数：回前台发现布局被挤到状态栏下面时 +1，强制重新插入
    @Published var albumEpoch = 0
    @Published var autoLockSeconds: Double = 10
    @Published var captureIntruder: Bool = true
    @Published var isScreenCaptured: Bool = false
    /// KDF 在后台跑的时候给个「解锁中」的反馈
    @Published var isUnlocking = false
    /// 相机被系统关掉时弹说明，而不是直接黑屏
    @Published var cameraDenied = false

    private var failedAttempts = 0
    private var lockedUntil: Date?
    private var lockoutStage = 0
    private var leftAt: Date?

    init() {
        let saved = UserDefaults.standard.double(forKey: "autoLockSeconds")
        autoLockSeconds = saved > 0 ? saved : 10
        if let savedCapture = UserDefaults.standard.object(forKey: "captureIntruder") as? Bool {
            captureIntruder = savedCapture
        }
        // 锁定状态要跨重启保留，否则强杀就能把计数清零
        failedAttempts = UserDefaults.standard.integer(forKey: "security.failures")
        lockoutStage = UserDefaults.standard.integer(forKey: "security.stage")
        if let t = UserDefaults.standard.object(forKey: "security.lockedUntil") as? Double {
            lockedUntil = Date(timeIntervalSince1970: t)
        }
        Vault.ensureDirs()
        Vault.clearTempPlayback()

        // 免密模式：钥匙串里有主密钥、而且和当前头部对得上，就直接开库进相册，
        // 不再显示计算器，也不需要输密码。
        if let header = VaultHeaderStore.shared.load(),
           let record = NoPassStore.load(matching: header.real),
           record.key.count == 32,
           let marker = VaultCrypto.decrypt(record.verifier, key: SymmetricKey(data: record.key)),
           marker == NoPassStore.marker {
            noPassword = true
            openVault(key: SymmetricKey(data: record.key), mode: .real, silent: true)
        }
    }

    // MARK: 是否有保险箱

    var hasVault: Bool {
        VaultHeaderStore.shared.load() != nil
    }

    // MARK: 上锁 / 解锁

    func lock() {
        // 免密模式没有可回退的密码入口，锁了就只能卡在计算器，所以不锁
        guard !noPassword else { return }
        Vault.clearTempPlayback()
        vault?.close()
        vault = nil
        ThumbCache.shared.clearAll()
        if stage != .calculator {
            withAnimation(.easeInOut(duration: 0.18)) {
                stage = .calculator
            }
        }
    }

    /// 120000 次 PBKDF2 放到后台跑，主线程只切状态
    func attemptUnlock(_ code: String) async {
        guard !isUnlocking else { return }
        if let until = lockedUntil, until > Date() { return }
        guard let header = VaultHeaderStore.shared.load() else { return }

        isUnlocking = true
        let realSlot = header.real
        let decoySlot = header.decoy
        let hit: (SymmetricKey, VaultMode)? = await Task.detached(priority: .userInitiated) {
            () -> (SymmetricKey, VaultMode)? in
            if let key = VaultCrypto.unwrap(realSlot, password: code) {
                return (key, .real)
            }
            if let slot = decoySlot, let key = VaultCrypto.unwrap(slot, password: code) {
                return (key, .decoy)
            }
            return nil
        }.value
        isUnlocking = false

        if let hit {
            resetFailures()
            openVault(key: hit.0, mode: hit.1)
        } else {
            registerFailure()
        }
    }

    func unlockWithRecoveredKey(_ key: SymmetricKey, mode: VaultMode = .real) {
        resetFailures()
        openVault(key: key, mode: mode)
    }

    private func openVault(key: SymmetricKey, mode: VaultMode, silent: Bool = false) {
        let v = Vault(mode: mode, key: key)
        v.open()
        vault = v
        vaultMode = mode
        obscured = false
        // 只并进真空间：假密码进去看到的必须还是空的
        if mode == .real {
            QuickCaptureStore.shared.importAll(into: v)
        }
        if silent {
            stage = .unlocked
        } else {
            Haptics.success()
            withAnimation(.easeInOut(duration: 0.18)) {
                stage = .unlocked
            }
        }
    }

    private func registerFailure() {
        failedAttempts += 1
        UserDefaults.standard.set(failedAttempts, forKey: "security.failures")
        captureIntruderShot()
        if failedAttempts == 3 {
            showingRecovery = true
        }
        if failedAttempts >= 5 {
            // 30 秒 → 2 分钟 → 10 分钟 → 1 小时，并且写盘，强杀不清零
            lockoutStage = min(lockoutStage + 1, 4)
            let waits: [Double] = [30, 120, 600, 3600]
            let wait = waits[lockoutStage - 1]
            lockedUntil = Date().addingTimeInterval(wait)
            failedAttempts = 0
            UserDefaults.standard.set(lockoutStage, forKey: "security.stage")
            UserDefaults.standard.set(0, forKey: "security.failures")
            UserDefaults.standard.set(lockedUntil!.timeIntervalSince1970, forKey: "security.lockedUntil")
        }
    }

    /// 输错一次就录一段 9 秒带声音的短片，存进「闯入者」
    private func captureIntruderShot() {
        guard captureIntruder, IntruderCamera.shared.isAuthorized else { return }
        IntruderCamera.shared.recordVideo(seconds: 9) { url in
            guard let url, let data = try? Data(contentsOf: url), !data.isEmpty else { return }
            IntruderStore.shared.add(data, kind: .video)
            try? FileManager.default.removeItem(at: url)
        }
    }

    func resetFailures() {
        failedAttempts = 0
        lockoutStage = 0
        lockedUntil = nil
        UserDefaults.standard.removeObject(forKey: "security.failures")
        UserDefaults.standard.removeObject(forKey: "security.stage")
        UserDefaults.standard.removeObject(forKey: "security.lockedUntil")
    }

    var isLockedOut: Bool {
        if let until = lockedUntil, until > Date() { return true }
        return false
    }

    // MARK: 初始化完成

    func completeSetup(password: String, recoveryCode: String) async {
        isUnlocking = true
        let key = VaultCrypto.newMasterKey()
        let slots = await Task.detached(priority: .userInitiated) { () -> (KeySlot, KeySlot) in
            (VaultCrypto.wrap(key, password: password), VaultCrypto.wrap(key, password: recoveryCode))
        }.value
        let header = VaultHeader(
            version: 1,
            real: slots.0,
            decoy: nil,
            recovery: slots.1,
            decoyRecovery: nil,
            decoyKeySealed: nil
        )
        VaultHeaderStore.shared.save(header)
        NoPassStore.clear()
        noPassword = false
        Vault.ensureDirs()
        isUnlocking = false
        showingSetup = false
        openVault(key: key, mode: .real)
        prepareCamera()
    }

    /// 进相机前先看权限，被关了就给说明而不是黑屏
    @discardableResult
    func beginCapture() -> Bool {
        guard hasVault else { return false }
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        if status == .denied || status == .restricted {
            cameraDenied = true
            return false
        }
        showingCapture = true
        return true
    }

    // MARK: 场景切换

    func scenePhaseChanged(_ phase: ScenePhase) {
        switch phase {
        case .active:
            // 先判断要不要锁，再撤掉遮罩，避免相册闪一帧
            if stage == .unlocked, let t = leftAt, Date().timeIntervalSince(t) >= autoLockSeconds {
                lock()
            }
            let wasObscured = obscured
            obscured = false
            leftAt = nil
            // 相册在后台期间一直留在视图树里（免密模式不锁，密码模式离开时间短也不锁），
            // 布局偶尔会用「安全区为 0」的状态算一次然后缓存住，回来就顶到状态栏下面。
            if wasObscured, stage == .unlocked { scheduleLayoutSelfHeal() }
        case .inactive:
            // 我们自己弹出的系统弹窗（删照片确认、相册权限）会让 App 短暂 inactive；
            // 这时把相册收起来的话，弹窗一关整页会重排，导航栏会闪一下压到状态栏
            if systemUIDepth > 0 { return }
            obscured = true
            if leftAt == nil { leftAt = Date() }
        case .background:
            obscured = true
            if leftAt == nil { leftAt = Date() }
        @unknown default:
            break
        }
    }

    /// 回前台后探测相册的导航栏是不是被顶到了状态栏下面，是就整体重建一次相册视图。
    /// 正常时不触发，所以不会白白丢掉当前页面和进行中的导入。
    private func scheduleLayoutSelfHeal() {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard stage == .unlocked, !obscured else { return }
            if LayoutProbe.albumTopIsBroken() { albumEpoch += 1 }
        }
    }

    /// 标记"接下来弹的是我们自己的系统弹窗"，期间的 inactive 不当成离开
    func beginSystemUI() { systemUIDepth += 1 }
    func endSystemUI() { systemUIDepth = max(0, systemUIDepth - 1) }

    func screenshotDetected() {
        if stage == .unlocked { lock() }
    }

    /// 录屏 / 投屏一开始就把相册收起来
    func screenCaptureChanged(_ capturing: Bool) {
        isScreenCaptured = capturing
        // 免密模式本来就不防截屏，这里再盖一层会把自己卡在黑屏
        guard !noPassword else { return }
        if capturing, stage == .unlocked {
            obscured = true
            lock()
        }
    }

    // MARK: 密码管理

    /// 关闭密码：把主密钥交给本机钥匙串保管，下次启动直接进相册
    @discardableResult
    func disablePassword() -> Bool {
        guard vaultMode == .real, let v = vault,
              let header = VaultHeaderStore.shared.load() else { return false }
        guard NoPassStore.save(key: v.key, header: header) else { return false }
        noPassword = true
        resetFailures()
        return true
    }

    /// 重新设置密码：用内存里的主密钥重新包一条密码槽，再清掉免密钥匙
    @discardableResult
    func enablePassword(_ code: String) -> Bool {
        guard vaultMode == .real, let v = vault,
              let header = VaultHeaderStore.shared.load() else { return false }
        // 假密码和真密码不能撞，否则真密码会被优先命中，第二空间永远进不去
        if let decoy = header.decoy, VaultCrypto.unwrap(decoy, password: code) != nil {
            return false
        }
        var updated = header
        updated.real = VaultCrypto.wrap(v.key, password: code)
        VaultHeaderStore.shared.save(updated)
        NoPassStore.clear()
        noPassword = false
        resetFailures()
        leftAt = nil
        return true
    }

    /// 校验当前空间的密码是否正确（不改）
    func verifyCurrentPassword(_ code: String) -> Bool {
        guard let header = VaultHeaderStore.shared.load() else { return false }
        if vaultMode == .real {
            return VaultCrypto.unwrap(header.real, password: code) != nil
        }
        guard let slot = header.decoy else { return false }
        return VaultCrypto.unwrap(slot, password: code) != nil
    }

    /// 修改当前空间的 6 位密码
    func changePassword(current: String, new: String) -> Bool {
        guard let header = VaultHeaderStore.shared.load(), let v = vault else { return false }
        var updated = header
        if vaultMode == .real {
            guard VaultCrypto.unwrap(header.real, password: current) != nil else { return false }
            // 主密码不能和第二空间密码撞，否则解锁时会被主密码优先命中
            if let decoy = header.decoy, VaultCrypto.unwrap(decoy, password: new) != nil { return false }
            updated.real = VaultCrypto.wrap(v.key, password: new)
        } else {
            guard let slot = header.decoy, VaultCrypto.unwrap(slot, password: current) != nil else { return false }
            // 第二空间密码也不能和主密码撞，否则它永远进不去
            if VaultCrypto.unwrap(header.real, password: new) != nil { return false }
            updated.decoy = VaultCrypto.wrap(v.key, password: new)
        }
        VaultHeaderStore.shared.save(updated)
        NoPassStore.clear()
        noPassword = false
        return true
    }

    /// 设置或修改假密码（只在真空间里做）
    func setDecoyPassword(_ code: String) -> Bool {
        guard let header = VaultHeaderStore.shared.load(), let v = vault, vaultMode == .real else { return false }
        // 不能和主密码相同
        if VaultCrypto.unwrap(header.real, password: code) != nil { return false }

        var updated = header
        let decoyKey: SymmetricKey
        let reusedKey: Bool
        if let sealedData = header.decoyKeySealed,
           let raw = VaultCrypto.decrypt(sealedData, key: v.key),
           raw.count == 32 {
            decoyKey = SymmetricKey(data: raw)
            reusedKey = true
        } else {
            decoyKey = VaultCrypto.newMasterKey()
            reusedKey = false
        }
        let rawKey = decoyKey.withUnsafeBytes { Data($0) }
        updated.decoy = VaultCrypto.wrap(decoyKey, password: code)
        updated.decoyKeySealed = VaultCrypto.encrypt(rawKey, key: v.key)
        // 换了新的子密钥，旧恢复码就解不开它了，必须一起失效
        if !reusedKey { updated.decoyRecovery = nil }
        VaultHeaderStore.shared.save(updated)
        Vault.ensureDirs()
        return true
    }

    func removeDecoy() {
        guard let header = VaultHeaderStore.shared.load() else { return }
        var updated = header
        updated.decoy = nil
        // 关闭后旧恢复码不能再把第二空间打开
        updated.decoyRecovery = nil
        VaultHeaderStore.shared.save(updated)
    }

    var hasDecoy: Bool {
        VaultHeaderStore.shared.load()?.decoy != nil
    }

    func regenerateRecoveryCode() -> String {
        let code = VaultCrypto.newRecoveryCode()
        guard let header = VaultHeaderStore.shared.load(), let v = vault else { return code }
        var updated = header
        if vaultMode == .decoy {
            // 第二空间恢复码只包子密钥 S，绝不能覆盖主空间的 recovery 槽
            updated.decoyRecovery = VaultCrypto.wrap(v.key, password: code)
        } else {
            updated.recovery = VaultCrypto.wrap(v.key, password: code)
        }
        VaultHeaderStore.shared.save(updated)
        return code
    }

    /// 恢复码既可能属于主空间，也可能属于第二空间；返回命中的密钥和空间
    func recoverAccount(with code: String) -> (key: SymmetricKey, mode: VaultMode)? {
        guard let header = VaultHeaderStore.shared.load() else { return nil }
        if let slot = header.recovery, let key = VaultCrypto.unwrap(slot, password: code) {
            return (key, .real)
        }
        if let slot = header.decoyRecovery, let key = VaultCrypto.unwrap(slot, password: code) {
            return (key, .decoy)
        }
        return nil
    }

    func verifyRecoveryCode(_ code: String) -> SymmetricKey? {
        recoverAccount(with: code)?.key
    }

    /// 用恢复码重设对应空间的密码
    func resetPassword(key: SymmetricKey, mode: VaultMode, new: String) {
        guard let header = VaultHeaderStore.shared.load() else { return }
        var updated = header
        if mode == .decoy {
            updated.decoy = VaultCrypto.wrap(key, password: new)
        } else {
            updated.real = VaultCrypto.wrap(key, password: new)
        }
        VaultHeaderStore.shared.save(updated)
        NoPassStore.clear()
        noPassword = false
    }

    /// 用恢复码重设主密码（保留旧调用）
    func resetRealPassword(key: SymmetricKey, new: String) {
        resetPassword(key: key, mode: .real, new: new)
    }

    // MARK: 自动上锁设置

    func setAutoLock(_ seconds: Double) {
        autoLockSeconds = seconds
        UserDefaults.standard.set(seconds, forKey: "autoLockSeconds")
    }

    func setCaptureIntruder(_ on: Bool) {
        captureIntruder = on
        UserDefaults.standard.set(on, forKey: "captureIntruder")
        if on {
            Task { _ = await IntruderCamera.shared.requestAccess() }
        }
    }

    /// 初始化时就把相机权限要到，免得真输错密码时弹框
    func prepareCamera() {
        guard captureIntruder else { return }
        Task { _ = await IntruderCamera.shared.requestAccess() }
    }
}
