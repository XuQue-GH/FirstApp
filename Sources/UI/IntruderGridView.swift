import SwiftUI
import UIKit

struct IntruderGridView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = IntruderStore.shared

    @State private var preview: IntruderShot?
    @State private var showClear = false

    private let columns = [
        GridItem(.flexible(), spacing: 3),
        GridItem(.flexible(), spacing: 3),
        GridItem(.flexible(), spacing: 3)
    ]

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                if store.items.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "eye.slash")
                            .font(.system(size: 38, weight: .ultraLight))
                            .foregroundColor(Color(white: 0.35))
                        Text("还没有记录")
                            .font(.system(size: 16))
                            .foregroundColor(Theme.textDim)
                    }
                } else {
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 3) {
                            ForEach(store.items) { shot in
                                Button {
                                    preview = shot
                                } label: {
                                    IntruderThumb(store: store, shot: shot)
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button(role: .destructive) {
                                        store.delete(shot)
                                    } label: {
                                        Label("删除", systemImage: "trash")
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 3)
                    }
                }
            }
            .navigationTitle("闯入者")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("清空") { showClear = true }
                        .disabled(store.items.isEmpty)
                }
            }
            .confirmationDialog("清空所有记录？", isPresented: $showClear, titleVisibility: .visible) {
                Button("清空", role: .destructive) { store.clearAll() }
                Button("取消", role: .cancel) { }
            }
            .fullScreenCover(item: $preview) { shot in
                IntruderFullView(store: store, shot: shot)
            }
        }
        .preferredColorScheme(.dark)
    }
}

struct IntruderThumb: View {
    let store: IntruderStore
    let shot: IntruderShot
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Rectangle().fill(Color(white: 0.12))
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .clipped()
        .task(id: shot.id) {
            if image == nil {
                image = await Task.detached(priority: .userInitiated) { store.image(for: shot) }.value
            }
        }
    }
}

struct IntruderFullView: View {
    let store: IntruderStore
    let shot: IntruderShot

    @Environment(\.dismiss) private var dismiss
    @State private var image: UIImage?
    @State private var showDelete = false

    private var timeText: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy年M月d日 HH:mm:ss"
        return formatter.string(from: shot.createdAt)
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                ProgressView().tint(.white)
            }

            VStack {
                HStack {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundColor(.white)
                            .frame(width: 38, height: 38)
                            .background(Circle().fill(Color.black.opacity(0.45)))
                    }
                    Spacer()
                    Button { showDelete = true } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(.white)
                            .frame(width: 38, height: 38)
                            .background(Circle().fill(Color.black.opacity(0.45)))
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 6)

                Spacer()

                Text(timeText)
                    .font(.system(size: 13))
                    .foregroundColor(.white.opacity(0.75))
                    .padding(.bottom, 30)
            }
        }
        .preferredColorScheme(.dark)
        .task(id: shot.id) {
            image = await Task.detached(priority: .userInitiated) { store.image(for: shot) }.value
        }
        .confirmationDialog("删除这张记录？", isPresented: $showDelete, titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                store.delete(shot)
                dismiss()
            }
            Button("取消", role: .cancel) { }
        }
    }
}
