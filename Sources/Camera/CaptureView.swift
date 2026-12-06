import SwiftUI
import AVFoundation
import UIKit

enum CaptureMode: String, CaseIterable {
    case photo = "照片"
    case video = "视频"
}

// MARK: - 相机模型

final class CaptureModel: NSObject, ObservableObject {
    let session = AVCaptureSession()
    private let photoOutput = AVCapturePhotoOutput()
    private let movieOutput = AVCaptureMovieFileOutput()
    private let queue = DispatchQueue(label: "pa.capture")

    @Published var ready = false
    @Published var denied = false
    @Published var recording = false
    @Published var elapsed = 0
    @Published var savedCount = 0

    private var photoDone: ((Data?) -> Void)?
    private var timer: Timer?

    func start() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            configureAndRun()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    if granted {
                        self?.configureAndRun()
                    } else {
                        self?.denied = true
                    }
                }
            }
        default:
            denied = true
        }
    }

    private func configureAndRun() {
        queue.async {
            guard !self.session.isRunning else { return }
            self.session.beginConfiguration()
            self.session.sessionPreset = .high

            if let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
               let input = try? AVCaptureDeviceInput(device: device),
               self.session.canAddInput(input) {
                self.session.addInput(input)
            }
            if self.session.canAddOutput(self.photoOutput) {
                self.session.addOutput(self.photoOutput)
            }
            if self.session.canAddOutput(self.movieOutput) {
                self.session.addOutput(self.movieOutput)
            }
            self.session.commitConfiguration()
            self.session.startRunning()
            // 只有前置之外的一个摄像头时不能切，够用就行
            DispatchQueue.main.async { self.ready = true }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        queue.async {
            if self.session.isRunning { self.session.stopRunning() }
        }
    }

    func switchCamera() {
        queue.async {
            guard let current = self.session.inputs.first as? AVCaptureDeviceInput else { return }
            let target: AVCaptureDevice.Position = current.device.position == .back ? .front : .back
            guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: target),
                  let input = try? AVCaptureDeviceInput(device: device) else { return }
            self.session.beginConfiguration()
            self.session.removeInput(current)
            if self.session.canAddInput(input) {
                self.session.addInput(input)
            } else {
                self.session.addInput(current)
            }
            self.session.commitConfiguration()
        }
    }

    // MARK: 拍照

    func capturePhoto(completion: @escaping (Data?) -> Void) {
        photoDone = completion
        let settings = AVCapturePhotoSettings()
        photoOutput.capturePhoto(with: settings, delegate: self)
    }

    // MARK: 录像

    func startRecording() {
        guard movieOutput.isRecording == false else { return }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("cap-\(UUID().uuidString).mov")
        try? FileManager.default.removeItem(at: url)
        movieOutput.maxRecordedDuration = CMTime(seconds: 300, preferredTimescale: 600)
        movieOutput.startRecording(to: url, recordingDelegate: self)
        recording = true
        elapsed = 0
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            DispatchQueue.main.async { self?.elapsed += 1 }
        }
    }

    func stopRecording() {
        guard movieOutput.isRecording else { return }
        movieOutput.stopRecording()
    }

    private func finishRecording(at url: URL, ok: Bool) {
        timer?.invalidate()
        timer = nil
        recording = false
        if ok, QuickCaptureStore.shared.saveVideo(url) {
            savedCount += 1
            Haptics.success()
        } else {
            Haptics.error()
        }
        try? FileManager.default.removeItem(at: url)
    }
}

extension CaptureModel: AVCapturePhotoCaptureDelegate {
    func photoOutput(_ output: AVCapturePhotoOutput,
                     didFinishProcessingPhoto photo: AVCapturePhoto,
                     error: Error?) {
        let data = error == nil ? photo.fileDataRepresentation() : nil
        DispatchQueue.main.async {
            self.photoDone?(data)
            self.photoDone = nil
        }
    }
}

extension CaptureModel: AVCaptureFileOutputRecordingDelegate {
    func fileOutput(_ output: AVCaptureFileOutput,
                    didFinishRecordingTo outputFileURL: URL,
                    from connections: [AVCaptureConnection],
                    error: Error?) {
        let ok = (error == nil)
        DispatchQueue.main.async {
            self.finishRecording(at: outputFileURL, ok: ok)
        }
    }
}

// MARK: - 界面

struct CaptureView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = CaptureModel()

    @State private var mode: CaptureMode = .photo
    @State private var toast: String?
    @State private var flash = false
    @State private var busy = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            CameraPreview(session: model.session)
                .ignoresSafeArea()

            if model.denied {
                VStack(spacing: 10) {
                    Image(systemName: "camera.fill")
                        .font(.system(size: 36))
                        .foregroundColor(Color(white: 0.5))
                    Text("没有相机权限")
                        .foregroundColor(.white)
                    Text("到「设置 → 计算器 → 相机」里打开")
                        .font(.system(size: 13))
                        .foregroundColor(Color(white: 0.55))
                }
            }

            VStack {
                topBar
                Spacer()
                bottomBar
            }

            if flash {
                Color.white.ignoresSafeArea()
            }

            if let toast {
                VStack {
                    Spacer()
                    Text(toast)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .background(Capsule().fill(Color.black.opacity(0.6)))
                        .padding(.bottom, 168)
                }
                .transition(.opacity)
            }
        }
        .preferredColorScheme(.dark)
        .statusBarHidden(true)
        .onAppear { model.start() }
        .onDisappear { model.stop() }
    }

    private var topBar: some View {
        HStack {
            Button {
                if model.recording { model.stopRecording() }
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 38, height: 38)
                    .background(Circle().fill(Color.black.opacity(0.45)))
            }

            Spacer()

            Picker("模式", selection: $mode) {
                ForEach(CaptureMode.allCases, id: \.self) { item in
                    Text(item.rawValue).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 160)
            .disabled(model.recording)

            Spacer()

            Button {
                model.switchCamera()
                Haptics.tap()
            } label: {
                Image(systemName: "arrow.triangle.2.circlepath.camera")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 38, height: 38)
                    .background(Circle().fill(Color.black.opacity(0.45)))
            }
            .disabled(model.recording)
        }
        .padding(.horizontal, 18)
        .padding(.top, 8)
    }

    private var bottomBar: some View {
        VStack(spacing: 14) {
            if model.recording {
                Text(timeText(model.elapsed))
                    .font(.system(size: 15, weight: .medium, design: .monospaced))
                    .foregroundColor(.red)
            }

            Button {
                shutter()
            } label: {
                ZStack {
                    Circle()
                        .stroke(Color.white.opacity(0.9), lineWidth: 4)
                        .frame(width: 76, height: 76)
                    if mode == .photo {
                        Circle()
                            .fill(busy ? Color.white.opacity(0.4) : Color.white)
                            .frame(width: 62, height: 62)
                    } else {
                        RoundedRectangle(cornerRadius: model.recording ? 6 : 31, style: .continuous)
                            .fill(Color.red)
                            .frame(width: model.recording ? 32 : 62,
                                   height: model.recording ? 32 : 62)
                    }
                }
            }
            .disabled(!model.ready || model.denied)

            Text(hintText)
                .font(.system(size: 12))
                .foregroundColor(Color(white: 0.6))
        }
        .padding(.bottom, 34)
    }

    private var hintText: String {
        if model.denied { return " " }
        if model.recording { return "点一下停止" }
        if mode == .video { return "点一下开始录像，最长 5 分钟" }
        return "拍完直接存进保险箱，解锁后就能看到"
    }

    private func timeText(_ seconds: Int) -> String {
        String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }

    private func shutter() {
        if mode == .photo {
            guard !busy else { return }
            busy = true
            model.capturePhoto { data in
                busy = false
                guard let data else {
                    Haptics.error()
                    return
                }
                flashScreen()
                if QuickCaptureStore.shared.savePhoto(data) {
                    model.savedCount += 1
                    Haptics.success()
                    showToast("已存入保险箱")
                } else {
                    Haptics.error()
                    showToast("没存上，再试一次")
                }
            }
        } else {
            if model.recording {
                model.stopRecording()
            } else {
                model.startRecording()
                Haptics.tap()
            }
        }
    }

    private func flashScreen() {
        flash = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            withAnimation(.easeOut(duration: 0.22)) { flash = false }
        }
    }

    private func showToast(_ text: String) {
        withAnimation(.easeOut(duration: 0.15)) { toast = text }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            withAnimation(.easeIn(duration: 0.2)) { toast = nil }
        }
    }
}
