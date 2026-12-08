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
    private var grabStart: Date?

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
            if (try? device.lockForConfiguration()) != nil {
                if device.isExposureModeSupported(.continuousAutoExposure) {
                    device.exposureMode = .continuousAutoExposure
                }
                if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                    device.whiteBalanceMode = .continuousAutoWhiteBalance
                }
                device.unlockForConfiguration()
            }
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

    /// 启动会话并抓一帧；3.2 秒内抓不到就回调 nil
    func grab(_ completion: @escaping (UIImage?) -> Void) {
        guard isAuthorized else {
            completion(nil)
            return
        }
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.configureIfNeeded()
            self.videoQueue.async {
                self.grabStart = Date()
                self.grabHandler = completion
            }
            if !self.session.isRunning {
                self.session.startRunning()
            }
            self.sessionQueue.asyncAfter(deadline: .now() + 3.2) { [weak self] in
                guard let self else { return }
                self.videoQueue.async {
                    if let pending = self.grabHandler {
                        self.grabHandler = nil
                        self.grabStart = nil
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
            self.videoQueue.async {
                self.grabHandler = nil
                self.grabStart = nil
            }
            if self.session.isRunning { self.session.stopRunning() }
        }
    }

    // MARK: AVCaptureVideoDataOutputSampleBufferDelegate

    func captureOutput(_ output: AVCaptureOutput,
                       didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard let handler = grabHandler, let started = grabStart else { return }
        let elapsed = Date().timeIntervalSince(started)

        // 前置镜头刚启动的前几帧还没曝光完，全是黑的，先丢
        guard elapsed >= 0.5 else { return }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        // 仍然接近纯黑（曝光没完成或镜头被挡），继续等；过了 2.2 秒就认这一帧
        if elapsed < 2.2, isNearlyBlack(pixelBuffer) { return }

        grabHandler = nil
        grabStart = nil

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

    /// 抽点算平均亮度，近似纯黑就判为无效帧
    private func isNearlyBlack(_ buffer: CVPixelBuffer) -> Bool {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return false }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        let ptr = base.assumingMemoryBound(to: UInt8.self)
        var total = 0.0
        var count = 0
        var y = 0
        while y < height {
            let row = ptr + y * rowBytes
            var x = 0
            while x < width {
                let pixel = row + x * 4
                total += Double(pixel[0]) + Double(pixel[1]) + Double(pixel[2])
                count += 3
                x += 16
            }
            y += 16
        }
        guard count > 0 else { return false }
        return (total / Double(count)) < 8
    }
}
