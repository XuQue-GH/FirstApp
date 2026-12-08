import SwiftUI
import UIKit

@main
struct PrivateAlbumApp: App {
    @StateObject private var app = AppState()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(app)
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var scheme
    @AppStorage("appearance.mode") private var appearanceMode = "system"

    /// 手动固定时返回固定值，跟随系统时返回 nil
    private var overrideScheme: ColorScheme? {
        switch appearanceMode {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }

    private var resolvedScheme: ColorScheme { overrideScheme ?? scheme }

    var body: some View {
        Group {
            if app.stage == .unlocked, let vault = app.vault {
                // 相册必须是这一层的主视图，TabView / NavigationStack 不能再和
                // 计算器并排塞进 ZStack；否则从后台回来导航栏会丢掉顶部安全区，
                // 工具栏按钮直接顶到状态栏上。计算器改成盖在上面的 overlay。
                //
                // 另外，切后台时不要给相册挂任何会变的修饰符（透明度、是否可点），
                // 那一刻系统给的安全区是 0，重排一次的结果会被缓存住。
                // albumEpoch 只在探测到布局已经坏掉时 +1，用来强制重新插入。
                AlbumRootView(vault: vault, mode: app.vaultMode)
                    .id(app.albumEpoch)
                    .overlay {
                        if app.obscured {
                            CalculatorView()
                        }
                    }
            } else {
                CalculatorView()
            }
        }
        .background(Color(.systemBackground).ignoresSafeArea())
        .palette(resolvedScheme)
        .preferredColorScheme(overrideScheme)
        .onChange(of: scenePhase) { newPhase in
            app.scenePhaseChanged(newPhase)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.userDidTakeScreenshotNotification)) { _ in
            app.screenshotDetected()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIScreen.capturedDidChangeNotification)) { _ in
            app.screenCaptureChanged(UIScreen.main.isCaptured)
        }
        .onAppear {
            app.screenCaptureChanged(UIScreen.main.isCaptured)
        }
        .fullScreenCover(isPresented: $app.showingSetup) {
            SetupView()
        }
        .fullScreenCover(isPresented: $app.showingRecovery) {
            RecoveryView()
        }
        .alert("相机被禁用", isPresented: $app.cameraDenied) {
            Button("打开设置") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            Button("好", role: .cancel) { }
        } message: {
            Text("到 设置 › 隐私与安全性 › 相机 里允许「计算器」使用，再回来拍。")
        }
    }
}
