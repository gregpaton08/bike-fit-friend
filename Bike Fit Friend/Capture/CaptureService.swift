import AVFoundation
import Foundation

/// Camera session lifecycle and 60fps frame delivery (§3.2). All session work
/// happens on a dedicated queue; frames are handed to `frameHandler` on that
/// queue and must never touch the main thread (§3.3).
nonisolated final class CaptureService: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    enum CaptureError: LocalizedError {
        case permissionDenied
        case noCamera
        case configurationFailed

        var errorDescription: String? {
            switch self {
            case .permissionDenied: return "Camera access denied. Enable it in Settings to record."
            case .noCamera: return "No back camera available."
            case .configurationFailed: return "Could not configure the camera."
            }
        }
    }

    let session = AVCaptureSession()
    let queue = DispatchQueue(label: "com.bikefit.capture", qos: .userInitiated)
    private let output = AVCaptureVideoDataOutput()
    private var configured = false

    /// Called on the capture queue for every frame.
    var frameHandler: (@Sendable (CMSampleBuffer) -> Void)?

    func configure() async throws {
        guard !configured else { return }
        let granted = await AVCaptureDevice.requestAccess(for: .video)
        guard granted else { throw CaptureError.permissionDenied }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                do {
                    try self.configureOnQueue()
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func configureOnQueue() throws {
        session.beginConfiguration()
        defer { session.commitConfiguration() }

        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else {
            throw CaptureError.noCamera
        }
        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input) else { throw CaptureError.configurationFailed }
        session.addInput(input)

        // Prefer 1920×1080 @ 60fps; fall back to any 60fps format, then the
        // device default (§8, risk table: 30fps fallback is acceptable).
        if let format = Self.pickFormat(for: device) {
            try device.lockForConfiguration()
            device.activeFormat = format.format
            let duration = CMTime(value: 1, timescale: CMTimeScale(format.fps))
            device.activeVideoMinFrameDuration = duration
            device.activeVideoMaxFrameDuration = duration
            device.unlockForConfiguration()
        }

        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)
        guard session.canAddOutput(output) else { throw CaptureError.configurationFailed }
        session.addOutput(output)
        configured = true
    }

    private static func pickFormat(for device: AVCaptureDevice) -> (format: AVCaptureDevice.Format, fps: Int)? {
        var best: (format: AVCaptureDevice.Format, fps: Int, score: Int)?
        for format in device.formats {
            let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            guard dims.width >= 1280 else { continue }
            let maxRate = format.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0
            guard maxRate >= 30 else { continue }
            let fps = maxRate >= 60 ? 60 : 30
            // Score: 60fps strongly preferred, exact 1080p preferred, smaller
            // resolutions preferred over 4K (thermal/battery, §9).
            var score = fps == 60 ? 1000 : 0
            if dims.width == 1920 && dims.height == 1080 { score += 500 }
            score -= abs(Int(dims.width) - 1920) / 100
            if best == nil || score > best!.score {
                best = (format, fps, score)
            }
        }
        return best.map { ($0.format, $0.fps) }
    }

    /// Rotates delivered buffers so they are upright for the current interface
    /// orientation (pose detection and recording then both see upright video).
    func setRotationAngle(_ angle: CGFloat) {
        queue.async {
            if let connection = self.output.connection(with: .video),
               connection.isVideoRotationAngleSupported(angle) {
                connection.videoRotationAngle = angle
            }
        }
    }

    func start() {
        queue.async {
            if !self.session.isRunning {
                self.session.startRunning()
            }
        }
    }

    func stop() {
        queue.async {
            if self.session.isRunning {
                self.session.stopRunning()
            }
        }
    }

    // MARK: - AVCaptureVideoDataOutputSampleBufferDelegate

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        frameHandler?(sampleBuffer)
    }
}
