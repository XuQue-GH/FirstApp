import Foundation
import AVFoundation
import UIKit
import CoreImage

/// 输错密码时用前置摄像头抓一帧。不触发快门声，取到一帧就停。
final class IntruderCamera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    static let shared = IntruderCamera()

    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "pa.intruder.session")
    private let videoQueue = DispatchQueue(label: "pa.intruder.video")
    private let context = CIContext(options: nil)

    private var configured = false
    private var grabHandler: ((UIImage?) -> Void)?

    override init() {
        super.init()
    }

    var isAuthorized: Bool {
        AVCaptureDevice.authorizationStatus(for: .video) == .authorized
    }

    var status: AVAuthorizationStatus {
        AVCaptureDevice.authorizationStatus(for: .video)
    }

    func requestAccess() async -> Bool {
        let current = status
        if current == .authorized { return true }
        if current == .denied || current == .restricted { return false }
        return await withCheckedContinuation { continuation in
            AVCaptureDevice.requestAccess(for: .video) { granted in
                continuation.resume(returning: granted)
            }
        }
    }

    // MARK: 配置

    private func configureIfNeeded() {
        guard !configured else { return }
        configured = true
        session.beginConfiguration()
        session.sessionPreset = .high

        let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front)
            ?? AVCaptureDevice.default(for: .video)

        if let device, let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) {
            session.addInput(input)
        }

        let output = AVCaptureVideoDataOutput()
        output.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)
        ]
        output.setSampleBufferDelegate(self, queue: videoQueue)
        if session.canAddOutput(output) {
            session.addOutput(output)
            if let connection = output.connection(with: .video),
               connection.isVideoOrientationSupported {
                connection.videoOrientation = .portrait
            }
        }
        session.commitConfiguration()
    }

    // MARK: 抓拍

    /// 启动会话并抓一帧；2.5 秒内抓不到就回调 nil
    func grab(_ completion: @escaping (UIImage?) -> Void) {
        guard isAuthorized else {
            completion(nil)
            return
        }
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.configureIfNeeded()
            self.videoQueue.async { self.grabHandler = completion }
            if !self.session.isRunning {
                self.session.startRunning()
            }
            self.sessionQueue.asyncAfter(deadline: .now() + 2.5) { [weak self] in
                guard let self else { return }
                self.videoQueue.async {
                    if let pending = self.grabHandler {
                        self.grabHandler = nil
                        pending(nil)
                    }
                    self.sessionQueue.async {
                        if self.session.isRunning { self.session.stopRunning() }
                    }
                }
            }
        }
    }

    func stop() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.videoQueue.async { self.grabHandler = nil }
            if self.session.isRunning { self.session.stopRunning() }
        }
    }

    // MARK: AVCaptureVideoDataOutputSampleBufferDelegate

    func captureOutput(_ output: AVCaptureOutput,
                       didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard let handler = grabHandler else { return }
        grabHandler = nil

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            DispatchQueue.main.async { handler(nil) }
            return
        }
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        guard let cgImage = context.createCGImage(ciImage, from: ciImage.extent) else {
            DispatchQueue.main.async { handler(nil) }
            return
        }
        let image = UIImage(cgImage: cgImage, scale: 1, orientation: .up)
        DispatchQueue.main.async { handler(image) }

        sessionQueue.async {
            if self.session.isRunning { self.session.stopRunning() }
        }
    }
}
