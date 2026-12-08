import Foundation
import AVFoundation
import UIKit
import CoreImage

/// 输错密码时用前置摄像头抓一帧。不触发快门声，取到一帧就停。
final class IntruderCamera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    static let shared = IntruderCamera()

    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "pa.intruder.session")
    private let videoQueue = DispatchQueue(label: "pa.intruder.video")
    private let context = CIContext(options: nil)

    private var configured = false
    private var grabHandler: ((UIImage?) -> Void)?
    private var grabStart: Date?

    // 录像
    private var writer: AVAssetWriter?
    private var writerInput: AVAssetWriterInput?
    private var audioWriterInput: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var videoHandler: ((URL?) -> Void)?
    private var videoStart: CMTime?
    private var videoOutputURL: URL?
    private var recordStart: Date?
    private var recordSeconds: Double = 9
    private var finishing = false
    private var recording = false
    private var audioOutput: AVCaptureAudioDataOutput?
    private var audioInputAdded = false

    // 画面右下角烙日期时间
    private let stampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()
    private var stampSecond = -1
    private var stampImage: UIImage?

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
        audioInputAdded = false
        if AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
           let audioDevice = AVCaptureDevice.default(for: .audio),
           let audioInput = try? AVCaptureDeviceInput(device: audioDevice),
           session.canAddInput(audioInput) {
            session.addInput(audioInput)
            audioInputAdded = true
        }

        let microphoneOutput = AVCaptureAudioDataOutput()
        microphoneOutput.setSampleBufferDelegate(self, queue: videoQueue)
        if audioInputAdded, session.canAddOutput(microphoneOutput) {
            session.addOutput(microphoneOutput)
            audioOutput = microphoneOutput
        }

        session.commitConfiguration()
    }

    /// 用户在设置里改了麦克风权限就重建一次会话
    private func reconfigureIfAuthorizationChanged() {
        let micOK = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        guard configured, micOK != audioInputAdded else { return }
        if session.isRunning { session.stopRunning() }
        session.beginConfiguration()
        for input in session.inputs { session.removeInput(input) }
        for output in session.outputs { session.removeOutput(output) }
        session.commitConfiguration()
        audioOutput = nil
        configured = false
    }

    // MARK: 录像

    /// 启动会话录一段带声音的 H.264；暖机 0.5 秒后开始，录满 seconds 落盘
    func recordVideo(seconds: Double = 9, completion: @escaping (URL?) -> Void) {
        guard isAuthorized else {
            completion(nil)
            return
        }
        sessionQueue.async { [weak self] in
            guard let self else { return }
            guard !self.recording else { return }
            self.recording = true
            self.reconfigureIfAuthorizationChanged()
            self.configureIfNeeded()
            self.videoQueue.async {
                self.writer = nil
                self.writerInput = nil
                self.audioWriterInput = nil
                self.adaptor = nil
                self.videoStart = nil
                self.videoOutputURL = nil
                self.finishing = false
                self.recordSeconds = seconds
                self.recordStart = Date()
                self.videoHandler = completion
            }
            if !self.session.isRunning {
                self.session.startRunning()
            }
            self.sessionQueue.asyncAfter(deadline: .now() + seconds + 1.6) { [weak self] in
                guard let self else { return }
                self.videoQueue.async {
                    guard let pending = self.videoHandler else { return }
                    if let url = self.videoOutputURL, self.writer != nil {
                        self.finishVideo(url: url, handler: pending)
                        return
                    }
                    self.videoHandler = nil
                    self.recordStart = nil
                    self.recording = false
                    pending(nil)
                    self.sessionQueue.async {
                        if self.session.isRunning { self.session.stopRunning() }
                    }
                }
            }
        }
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
            self.reconfigureIfAuthorizationChanged()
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
                self.videoHandler = nil
                self.recordStart = nil
                self.recording = false
            }
            if self.session.isRunning { self.session.stopRunning() }
        }
    }

    // MARK: AVCaptureVideoDataOutputSampleBufferDelegate

    func captureOutput(_ output: AVCaptureOutput,
                       didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        if output is AVCaptureAudioDataOutput {
            handleAudioSample(sampleBuffer)
            return
        }

        if videoHandler != nil {
            handleVideoFrame(sampleBuffer)
            return
        }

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

    // MARK: 录像帧处理

    private func handleVideoFrame(_ sampleBuffer: CMSampleBuffer) {
        guard let handler = videoHandler, let started = recordStart else { return }
        let elapsed = Date().timeIntervalSince(started)

        // 暖机阶段不收
        guard elapsed >= 0.5 else { return }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        if writer == nil {
            // 还没出亮度，先别起 writer；超过 1.2 秒就凑合开始
            if elapsed < 1.2, isNearlyBlack(pixelBuffer) { return }
            startWriter(with: pixelBuffer)
        }
        guard let writer, let input = writerInput, let adaptor, let url = videoOutputURL else { return }

        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        if videoStart == nil {
            guard writer.startWriting() else {
                videoHandler = nil
                recordStart = nil
                DispatchQueue.main.async { handler(nil) }
                return
            }
            writer.startSession(atSourceTime: pts)
            videoStart = pts
        }

        if !finishing, elapsed < 0.5 + recordSeconds {
            if input.isReadyForMoreMediaData {
                drawStamp(on: pixelBuffer)
                adaptor.append(pixelBuffer, withPresentationTime: pts)
            }
        } else if !finishing {
            finishVideo(url: url, handler: handler)
        }
    }

    /// 每帧右下角画上当时的时间（秒级缓存文字图，避免每帧重排字）
    private func drawStamp(on buffer: CVPixelBuffer) {
        let now = Date()
        let second = Int(now.timeIntervalSince1970)
        if stampSecond != second || stampImage == nil {
            stampSecond = second
            stampImage = makeStampImage(text: stampFormatter.string(from: now))
        }
        guard let stamp = stampImage, let cgImage = stamp.cgImage else { return }

        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }

        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        guard let base = CVPixelBufferGetBaseAddress(buffer),
              let ctx = CGContext(data: base,
                                  width: width,
                                  height: height,
                                  bitsPerComponent: 8,
                                  bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return }

        // 位图坐标原点在左下，翻一次让 y 从顶部算
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)

        let size = stamp.size
        let rect = CGRect(x: 36,
                          y: CGFloat(height) - size.height - 64,
                          width: size.width,
                          height: size.height)
        ctx.interpolationQuality = .high
        ctx.draw(cgImage, in: rect)
    }

    private func makeStampImage(text: String) -> UIImage {
        let font = UIFont.monospacedDigitSystemFont(ofSize: 34, weight: .semibold)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: UIColor.white
        ]
        let textSize = (text as NSString).size(withAttributes: attributes)
        let size = CGSize(width: ceil(textSize.width) + 28, height: ceil(textSize.height) + 16)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { _ in
            UIColor.black.withAlphaComponent(0.4).setFill()
            UIBezierPath(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 8).fill()
            (text as NSString).draw(at: CGPoint(x: 14, y: 8), withAttributes: attributes)
        }
    }

    private func handleAudioSample(_ sampleBuffer: CMSampleBuffer) {
        guard let audioWriterInput, let start = videoStart, !finishing else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard pts >= start, audioWriterInput.isReadyForMoreMediaData else { return }
        audioWriterInput.append(sampleBuffer)
    }

    private func startWriter(with buffer: CVPixelBuffer) {
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("Intruder-\(UUID().uuidString).mp4")
        guard let w = try? AVAssetWriter(outputURL: url, fileType: .mp4) else { return }

        var settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height
        ]
        settings[AVVideoCompressionPropertiesKey] = [
            AVVideoAverageBitRateKey: 2_000_000,
            AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
        ]

        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = true
        // 数据口若没跟着竖屏转，这里补一个 90° 变换
        if width > height {
            input.transform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: CGFloat(height), ty: 0)
        }

        let attributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height
        ]
        let adapter = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input,
                                                           sourcePixelBufferAttributes: attributes)
        guard w.canAdd(input) else { return }
        w.add(input)

        if AVCaptureDevice.authorizationStatus(for: .audio) == .authorized {
            let audioSettings: [String: Any] = [
                AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
                AVSampleRateKey: 44100,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 96000
            ]
            let au = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            au.expectsMediaDataInRealTime = true
            if w.canAdd(au) {
                w.add(au)
                audioWriterInput = au
            }
        }

        writer = w
        writerInput = input
        adaptor = adapter
        videoOutputURL = url
    }

    private func finishVideo(url: URL, handler: @escaping (URL?) -> Void) {
        guard let writer, let input = writerInput else { return }
        finishing = true
        recording = false
        videoHandler = nil
        recordStart = nil
        videoStart = nil
        input.markAsFinished()
        audioWriterInput?.markAsFinished()
        writer.finishWriting { [weak self] in
            guard let self else { return }
            let ok = writer.status == .completed
            DispatchQueue.main.async { handler(ok ? url : nil) }
            self.videoQueue.async {
                self.writer = nil
                self.writerInput = nil
                self.audioWriterInput = nil
                self.adaptor = nil
                self.videoOutputURL = nil
                self.finishing = false
                if self.session.isRunning { self.session.stopRunning() }
            }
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
