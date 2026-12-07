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
        ZStack {
            CalculatorView()

            if app.stage == .unlocked, let vault = app.vault {
                AlbumRootView(vault: vault, mode: app.vaultMode)
                    .opacity(app.obscured ? 0 : 1)
                    .allowsHitTesting(!app.obscured)
                    .transition(.opacity)
            }
        }
        .background(Color(.systemBackground).ignoresSafeArea())
        .palette(resolvedScheme)
        .preferredColorScheme(overrideScheme)
        .onChange(of: scenePhase) { newPhase in
            app.scenePhaseChanged(newPhase)
            if newPhase == .active { SafeAreaRepair.run(delay: 0.3) }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.userDidTakeScreenshotNotification)) { _ in
            app.screenshotDetected()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIScreen.capturedDidChangeNotification)) { _ in
            app.screenCaptureChanged(UIScreen.main.isCaptured)
        }
        .onAppear {
            app.screenCaptureChanged(UIScreen.main.isCaptured)
            SafeAreaRepair.run(delay: 0.5)
        }
        .fullScreenCover(isPresented: $app.showingSetup) {
            SetupView()
        }
        .fullScreenCover(isPresented: $app.showingRecovery) {
            RecoveryView()
        }
    }
}
