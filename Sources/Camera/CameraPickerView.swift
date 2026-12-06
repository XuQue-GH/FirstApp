import SwiftUI
import AVFoundation
import UIKit

// MARK: - 取景器

final class CameraPreviewView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
}

struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession

    func makeUIView(context: Context) -> CameraPreviewView {
        let view = CameraPreviewView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ uiView: CameraPreviewView, context: Context) { }
}

// MARK: - 相机模型

final class CameraModel: NSObject, ObservableObject, AVCapturePhotoCaptureDelegate {
    let session = AVCaptureSession()
    private let output = AVCapturePhotoOutput()
    private let queue = DispatchQueue(label: "pa.camera.photo")
    private var completion: ((Data?) -> Void)?

    @Published var ready = false
    @Published var denied = false

    func start() {
        let current = AVCaptureDevice.authorizationStatus(for: .video)
        if current != .authorized {
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                guard let self else { return }
                if granted {
                    self.start()
                } else {
                    DispatchQueue.main.async { self.denied = true }
                }
            }
            return
        }
        queue.async {
            guard !self.session.isRunning else { return }
            self.session.beginConfiguration()
            self.session.sessionPreset = .photo
            if self.session.inputs.isEmpty,
               let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
                ?? AVCaptureDevice.default(for: .video),
               let input = try? AVCaptureDeviceInput(device: device),
               self.session.canAddInput(input) {
                self.session.addInput(input)
            }
            if self.session.outputs.isEmpty, self.session.canAddOutput(self.output) {
                self.session.addOutput(self.output)
            }
            self.session.commitConfiguration()
            self.session.startRunning()
            DispatchQueue.main.async { self.ready = true }
        }
    }

    func stop() {
        queue.async {
            if self.session.isRunning { self.session.stopRunning() }
        }
    }

    func capture(_ done: @escaping (Data?) -> Void) {
        completion = done
        let settings = AVCapturePhotoSettings()
        output.capturePhoto(with: settings, delegate: self)
    }

    func photoOutput(_ output: AVCapturePhotoOutput,
                     didFinishProcessingPhoto photo: AVCapturePhoto,
                     error: Error?) {
        let data = error == nil ? photo.fileDataRepresentation() : nil
        completion?(data)
        completion = nil
    }
}

// MARK: - 拍进保险箱

struct CameraPickerView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = CameraModel()
    @State private var working = false
    let onCapture: (Data) -> Void

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            CameraPreview(session: model.session)
                .ignoresSafeArea()

            if model.denied {
                VStack(spacing: 10) {
                    Image(systemName: "camera.fill").font(.system(size: 36))
                        .foregroundColor(Color(white: 0.5))
                    Text("没有相机权限")
                        .foregroundColor(.white)
                    Text("到「设置 → 计算器 → 相机」里打开")
                        .font(.system(size: 13))
                        .foregroundColor(Theme.textDim)
                }
            }

            VStack {
                HStack {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundColor(.white)
                            .frame(width: 38, height: 38)
                            .background(Circle().fill(Color.black.opacity(0.45)))
                    }
                    Spacer()
                }
                .padding(.horizontal, 18)
                .padding(.top, 6)

                Spacer()

                Button {
                    shoot()
                } label: {
                    ZStack {
                        Circle().stroke(Color.white, lineWidth: 4).frame(width: 74, height: 74)
                        Circle().fill(working ? Color.white.opacity(0.4) : Color.white)
                            .frame(width: 60, height: 60)
                    }
                }
                .disabled(working || model.denied)
                .padding(.bottom, 34)
            }
        }
        .preferredColorScheme(.dark)
        .onAppear { model.start() }
        .onDisappear { model.stop() }
    }

    private func shoot() {
        guard !working else { return }
        working = true
        model.capture { data in
            working = false
            if let data {
                onCapture(data)
                dismiss()
            }
        }
    }
}
