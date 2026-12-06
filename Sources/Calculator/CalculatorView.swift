import SwiftUI
import UIKit

struct CalculatorView: View {
    @EnvironmentObject private var app: AppState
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
        .background(Color.black.ignoresSafeArea())
        .sheet(isPresented: $showingHistory) {
            HistoryView(store: history)
        }
    }

    // MARK: 顶部

    private var topBar: some View {
        HStack {
            Button {
                showingHistory = true
            } label: {
                Text("历史")
                    .font(.system(size: 17))
                    .foregroundColor(Theme.textDim)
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
                    .foregroundColor(Theme.textDim)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }

            Text(engine.expressionLine)
                .font(.system(size: 26, weight: .light))
                .foregroundColor(Color(white: 0.72))
                .lineLimit(1)
                .minimumScaleFactor(0.4)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .frame(height: 32)

            Text(engine.liveLine)
                .font(.system(size: 78, weight: .light))
                .foregroundColor(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.3)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .frame(height: 90)

            HStack {
                Spacer()
                Button {
                    engine.backspace()
                } label: {
                    ZStack {
                        Circle().fill(Theme.keyNumber)
                        Image(systemName: "delete.left")
                            .font(.system(size: 18))
                            .foregroundColor(.white)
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
                CalcKey(title: "AC", bg: Theme.keyFunction, fg: .black,
                        width: keySize, height: keySize) { engine.clearAll() }
                CalcKey(title: "±", bg: Theme.keyFunction, fg: .black,
                        width: keySize, height: keySize) { engine.toggleSign() }
                CalcKey(title: "%", bg: Theme.keyFunction, fg: .black,
                        width: keySize, height: keySize) { engine.percent() }
                CalcKey(title: "÷", bg: Theme.blue, fg: .white,
                        width: keySize, height: keySize) { engine.setOp(.div) }
            }
            HStack(spacing: spacing) {
                CalcKey(title: "7", bg: Theme.keyNumber, fg: .white,
                        width: keySize, height: keySize) { engine.tapDigit("7") }
                CalcKey(title: "8", bg: Theme.keyNumber, fg: .white,
                        width: keySize, height: keySize) { engine.tapDigit("8") }
                CalcKey(title: "9", bg: Theme.keyNumber, fg: .white,
                        width: keySize, height: keySize) { engine.tapDigit("9") }
                CalcKey(title: "×", bg: Theme.blue, fg: .white,
                        width: keySize, height: keySize) { engine.setOp(.mul) }
            }
            HStack(spacing: spacing) {
                CalcKey(title: "4", bg: Theme.keyNumber, fg: .white,
                        width: keySize, height: keySize) { engine.tapDigit("4") }
                CalcKey(title: "5", bg: Theme.keyNumber, fg: .white,
                        width: keySize, height: keySize) { engine.tapDigit("5") }
                CalcKey(title: "6", bg: Theme.keyNumber, fg: .white,
                        width: keySize, height: keySize) { engine.tapDigit("6") }
                CalcKey(title: "−", bg: Theme.blue, fg: .white,
                        width: keySize, height: keySize) { engine.setOp(.sub) }
            }
            HStack(spacing: spacing) {
                CalcKey(title: "1", bg: Theme.keyNumber, fg: .white,
                        width: keySize, height: keySize) { engine.tapDigit("1") }
                CalcKey(title: "2", bg: Theme.keyNumber, fg: .white,
                        width: keySize, height: keySize) { engine.tapDigit("2") }
                CalcKey(title: "3", bg: Theme.keyNumber, fg: .white,
                        width: keySize, height: keySize) { engine.tapDigit("3") }
                CalcKey(title: "+", bg: Theme.blue, fg: .white,
                        width: keySize, height: keySize) { engine.setOp(.add) }
            }
            HStack(spacing: spacing) {
                CalcKey(title: "0", bg: Theme.keyNumber, fg: .white,
                        width: keySize * 2 + spacing, height: keySize,
                        action: { engine.tapDigit("0") },
                        alignLeading: true)
                CalcKey(title: ".", bg: Theme.keyNumber, fg: .white,
                        width: keySize, height: keySize) { engine.tapDigit(".") }
                CalcKey(title: "=", bg: Theme.blue, fg: .white,
                        width: keySize, height: keySize,
                        action: tapEquals,
                        longPressMin: engine.setupReady ? 3.0 : 0.5,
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

    private func longEquals() {
        if engine.setupReady {
            if !app.hasVault {
                app.showingSetup = true
            }
            return
        }
        if let code = engine.sixDigitCode {
            engine.clearAll()
            app.attemptUnlock(code)
        }
    }
}

// MARK: - 按键

struct CalcKey: View {
    let title: String
    let bg: Color
    let fg: Color
    let width: CGFloat
    let height: CGFloat
    let action: () -> Void
    var alignLeading: Bool = false
    var longPressMin: Double? = nil
    var onLongPress: (() -> Void)? = nil

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: height / 2, style: .continuous)
                .fill(bg)
            if alignLeading {
                HStack {
                    Text(title)
                        .font(.system(size: height * 0.38, weight: .regular))
                        .foregroundColor(fg)
                        .padding(.leading, height * 0.32)
                    Spacer()
                }
            } else {
                Text(title)
                    .font(.system(size: height * 0.38, weight: .regular))
                    .foregroundColor(fg)
            }
        }
        .frame(width: width, height: height)
        .contentShape(RoundedRectangle(cornerRadius: height / 2, style: .continuous))
        .onTapGesture { action() }
        .onLongPressGesture(minimumDuration: longPressMin ?? 0.6) { onLongPress?() }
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
                        .foregroundColor(Theme.textDim)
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
                                    .foregroundColor(.white)
                            }
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            .listRowBackground(Color.black)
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
                    .scrollContentBackground(.hidden)
                }
            }
            .background(Color.black.ignoresSafeArea())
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
        .preferredColorScheme(.dark)
    }
}
