import SwiftUI
import UIKit

struct CalculatorView: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.palette) private var palette
    @StateObject private var engine = CalculatorEngine()
    @StateObject private var history = HistoryStore()

    @State private var showingHistory = false

    var body: some View {
        GeometryReader { geo in
            let spacing: CGFloat = 12
            let side: CGFloat = 18
            let widthSize = (geo.size.width - side * 2 - spacing * 3) / 4
            let heightSize = (geo.size.height * 0.55 - spacing * 4) / 5
            let keySize = min(widthSize, heightSize)

            VStack(spacing: 0) {
                topBar
                Spacer(minLength: 0)
                displayArea
                Spacer(minLength: 6)
                keypad(keySize: keySize, spacing: spacing)
                    .padding(.horizontal, side)
                    .padding(.bottom, 6)
            }
        }
        .background(palette.background.ignoresSafeArea())
        .overlay {
            if app.isUnlocking {
                ProgressView()
                    .scaleEffect(0.8)
            }
        }
        .sheet(isPresented: $showingHistory) {
            HistoryView(store: history)
        }
        .fullScreenCover(isPresented: $app.showingCapture) {
            SystemCameraView(onCapture: { media in
                app.showingCapture = false
                switch media.kind {
                case .photo(let data):
                    _ = QuickCaptureStore.shared.savePhoto(data)
                case .video(let url):
                    Task.detached(priority: .userInitiated) {
                        QuickCaptureStore.shared.saveVideo(url)
                        try? FileManager.default.removeItem(at: url)
                    }
                }
            }, onCancel: {
                app.showingCapture = false
            })
            .ignoresSafeArea()
        }
        .onAppear { Haptics.prepare() }
    }

    // MARK: 顶部

    private var topBar: some View {
        HStack {
            Button {
                Haptics.tap()
                showingHistory = true
            } label: {
                Text("历史")
                    .font(.system(size: 17))
                    .foregroundColor(palette.textDim)
            }
            .opacity(history.records.isEmpty ? 0.0 : 1.0)
            .disabled(history.records.isEmpty)

            Spacer()
        }
        .padding(.horizontal, 22)
        .padding(.top, 6)
        .frame(height: 36)
    }

    // MARK: 显示区

    private var recentRecords: [CalcRecord] {
        Array(history.records.prefix(3).reversed())
    }

    private var displayArea: some View {
        VStack(alignment: .trailing, spacing: 4) {
            ForEach(recentRecords) { record in
                Text("\(record.expression)=\(record.result)")
                    .font(.system(size: 17))
                    .foregroundColor(palette.textDim)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }

            Text(engine.expressionLine)
                .font(.system(size: 26, weight: .light))
                .foregroundColor(palette.text.opacity(0.72))
                .lineLimit(1)
                .minimumScaleFactor(0.4)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .frame(height: 32)

            Text(engine.liveLine)
                .font(.system(size: 78, weight: .light))
                .foregroundColor(palette.text)
                .lineLimit(1)
                .minimumScaleFactor(0.3)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .frame(height: 90)

            HStack {
                Spacer()
                Button {
                    Haptics.key()
                    engine.backspace()
                } label: {
                    ZStack {
                        Circle().fill(palette.keyNumber)
                        Image(systemName: "delete.left")
                            .font(.system(size: 18))
                            .foregroundColor(palette.keyLabel)
                    }
                    .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 2)
        }
        .padding(.horizontal, 22)
    }

    // MARK: 键盘

    private func keypad(keySize: CGFloat, spacing: CGFloat) -> some View {
        VStack(spacing: spacing) {
            HStack(spacing: spacing) {
                CalcKey(title: "AC", fill: palette.keyFunction, label: palette.functionLabel,
                        width: keySize, height: keySize) { engine.clearAll() }
                CalcKey(title: "±", fill: palette.keyFunction, label: palette.functionLabel,
                        width: keySize, height: keySize) { engine.toggleSign() }
                CalcKey(title: "%", fill: palette.keyFunction, label: palette.functionLabel,
                        width: keySize, height: keySize) { engine.percent() }
                CalcKey(title: "÷", fill: palette.operatorFill, label: .white,
                        width: keySize, height: keySize,
                        action: { engine.setOp(.div) },
                        longPressMin: 1.0,
                        onLongPress: openCapture)
            }
            HStack(spacing: spacing) {
                CalcKey(title: "7", fill: palette.keyNumber, label: palette.keyLabel,
                        width: keySize, height: keySize) { engine.tapDigit("7") }
                CalcKey(title: "8", fill: palette.keyNumber, label: palette.keyLabel,
                        width: keySize, height: keySize) { engine.tapDigit("8") }
                CalcKey(title: "9", fill: palette.keyNumber, label: palette.keyLabel,
                        width: keySize, height: keySize) { engine.tapDigit("9") }
                CalcKey(title: "×", fill: palette.operatorFill, label: .white,
                        width: keySize, height: keySize) { engine.setOp(.mul) }
            }
            HStack(spacing: spacing) {
                CalcKey(title: "4", fill: palette.keyNumber, label: palette.keyLabel,
                        width: keySize, height: keySize) { engine.tapDigit("4") }
                CalcKey(title: "5", fill: palette.keyNumber, label: palette.keyLabel,
                        width: keySize, height: keySize) { engine.tapDigit("5") }
                CalcKey(title: "6", fill: palette.keyNumber, label: palette.keyLabel,
                        width: keySize, height: keySize) { engine.tapDigit("6") }
                CalcKey(title: "−", fill: palette.operatorFill, label: .white,
                        width: keySize, height: keySize) { engine.setOp(.sub) }
            }
            HStack(spacing: spacing) {
                CalcKey(title: "1", fill: palette.keyNumber, label: palette.keyLabel,
                        width: keySize, height: keySize) { engine.tapDigit("1") }
                CalcKey(title: "2", fill: palette.keyNumber, label: palette.keyLabel,
                        width: keySize, height: keySize) { engine.tapDigit("2") }
                CalcKey(title: "3", fill: palette.keyNumber, label: palette.keyLabel,
                        width: keySize, height: keySize) { engine.tapDigit("3") }
                CalcKey(title: "+", fill: palette.operatorFill, label: .white,
                        width: keySize, height: keySize) { engine.setOp(.add) }
            }
            HStack(spacing: spacing) {
                CalcKey(title: "0", fill: palette.keyNumber, label: palette.keyLabel,
                        width: keySize * 2 + spacing, height: keySize,
                        action: { engine.tapDigit("0") },
                        alignLeading: true)
                CalcKey(title: ".", fill: palette.keyNumber, label: palette.keyLabel,
                        width: keySize, height: keySize) { engine.tapDigit(".") }
                CalcKey(title: "=", fill: palette.operatorFill, label: .white,
                        width: keySize, height: keySize,
                        action: tapEquals,
                        longPressMin: 1.0,
                        onLongPress: longEquals)
            }
        }
    }

    // MARK: 动作

    private func tapEquals() {
        if let record = engine.equals() {
            history.add(expression: record.expression, result: record.result)
        }
    }

    /// 长按「÷」三秒：直接进相机，拍完存保险箱，解锁才看得到
    private func openCapture() {
        guard app.hasVault else { return }
        app.beginCapture()
    }

    private func longEquals() {
        if engine.setupReady {
            if !app.hasVault {
                Haptics.success()
                app.showingSetup = true
            }
            return
        }
        if let code = engine.sixDigitCode {
            engine.clearAll()
            Task { await app.attemptUnlock(code) }
        }
    }
}

// MARK: - 按键

struct CalcKey: View {
    @Environment(\.palette) private var palette

    let title: String
    let fill: Color
    let label: Color
    let width: CGFloat
    let height: CGFloat
    let action: () -> Void
    var alignLeading: Bool = false
    var longPressMin: Double? = nil
    var onLongPress: (() -> Void)? = nil

    @State private var isDown = false
    @State private var progress: CGFloat = 0
    @State private var holdTask: Task<Void, Never>?
    @State private var longFired = false
    @State private var startPoint: CGPoint?
    @State private var cancelled = false
    @State private var ringVisible = false

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: height / 2, style: .continuous)
    }

    var body: some View {
        ZStack {
            shape.fill(fill)

            if alignLeading {
                HStack(spacing: 0) {
                    keyLabel.padding(.leading, height * 0.32)
                    Spacer(minLength: 0)
                }
            } else {
                keyLabel
            }

            // 按下只改亮度：叠一层，松手 120ms 淡出
            shape.fill(palette.keyHighlight)
                .opacity(isDown ? 1 : 0)
                .animation(isDown ? nil : .easeOut(duration: 0.12), value: isDown)
        }
        .frame(width: width, height: height)
        .overlay { ring }
        .contentShape(shape)
        .gesture(pressGesture)
        .onDisappear {
            holdTask?.cancel()
            holdTask = nil
        }
    }

    private var keyLabel: some View {
        Text(title)
            .font(.system(size: height * 0.38, weight: .regular))
            .foregroundColor(label)
    }

    // 长按「=」「÷」时，键帽外侧 4pt 的那条细环
    @ViewBuilder
    private var ring: some View {
        if longPressMin != nil && ringVisible {
            Circle()
                .trim(from: 0, to: max(0.001, min(1, progress)))
                .stroke(palette.text.opacity(0.9),
                        style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                .frame(width: height + 8, height: height + 8)
                .rotationEffect(.degrees(-90))
                .allowsHitTesting(false)
        }
    }

    private var pressGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if !isDown {
                    isDown = true
                    cancelled = false
                    startPoint = value.startLocation
                    Haptics.key()
                    beginHold()
                } else if let s = startPoint,
                          hypot(value.location.x - s.x, value.location.y - s.y) > 24,
                          !cancelled {
                    cancelled = true
                    holdTask?.cancel()
                    holdTask = nil
                    progress = 0
                    ringVisible = false
                    isDown = false
                }
            }
            .onEnded { _ in
                let wasCancelled = cancelled
                isDown = false
                cancelled = false
                startPoint = nil
                holdTask?.cancel()
                holdTask = nil
                progress = 0
                ringVisible = false
                let fired = longFired
                longFired = false
                if !wasCancelled && !fired {
                    action()
                }
            }
    }

    private func beginHold() {
        longFired = false
        progress = 0
        ringVisible = false
        guard let min = longPressMin, let fire = onLongPress else { return }
        holdTask?.cancel()
        holdTask = Task { @MainActor in
            // 前 0.5 秒不出环，外人看不出这里藏着长按
            try? await Task.sleep(nanoseconds: 500_000_000)
            if Task.isCancelled { return }
            ringVisible = true
            let steps = 60
            let step = UInt64(max(min, 0.05) / Double(steps) * 1_000_000_000)
            for i in 1...steps {
                try? await Task.sleep(nanoseconds: step)
                if Task.isCancelled { return }
                progress = CGFloat(i) / CGFloat(steps)
            }
            if Task.isCancelled { return }
            ringVisible = false
            longFired = true
            fire()
        }
    }
}

// MARK: - 历史

struct HistoryView: View {
    @ObservedObject var store: HistoryStore
    @Environment(\.dismiss) private var dismiss
    @State private var showClearConfirm = false

    var body: some View {
        NavigationStack {
            Group {
                if store.records.isEmpty {
                    Text("暂无记录")
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        ForEach(store.records) { record in
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(record.expression)
                                    .font(.system(size: 15))
                                    .foregroundColor(.secondary)
                                Text(record.result)
                                    .font(.system(size: 24, weight: .light))
                                    .foregroundColor(.primary)
                            }
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button(role: .destructive) {
                                    store.delete(record)
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                            .contextMenu {
                                Button {
                                    UIPasteboard.general.string = "\(record.expression)=\(record.result)"
                                } label: {
                                    Label("拷贝", systemImage: "doc.on.doc")
                                }
                                Button(role: .destructive) {
                                    store.delete(record)
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("历史记录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("清空") { showClearConfirm = true }
                        .disabled(store.records.isEmpty)
                }
            }
            .alert("清空全部历史？", isPresented: $showClearConfirm) {
                Button("清空", role: .destructive) { store.clearAll() }
                Button("取消", role: .cancel) { }
            } message: {
                Text("清空后无法恢复")
            }
        }
    }
}
