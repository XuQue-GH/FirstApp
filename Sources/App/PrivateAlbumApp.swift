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
        .palette(scheme)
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
    }
}
