import AVFoundation
import Foundation

/// Everything recorded for one session, handed off for offline analysis.
nonisolated struct RecordingArtifacts: Sendable {
    var videoURL: URL
    var series: LandmarkSeries          // raw landmarks, timestamps relative to video start
    var duration: Double
    var width: Int
    var height: Int
    var startHostTime: Double
}

/// The live pipeline (§3.1): camera frames → Vision pose → confidence filter →
/// One Euro smoothing → live overlay snapshots, and optionally → video +
/// landmark recording. Runs entirely on the capture queue; the UI consumes
/// `updates` on the main actor.
nonisolated final class PosePipeline: @unchecked Sendable {
    struct LiveFrame: Sendable {
        var landmarks: FrameLandmarks?      // smoothed, for overlay drawing
        var bufferWidth = 0
        var bufferHeight = 0
        var kneeAngle: Double?
        var torsoAngle: Double?
        var elbowAngle: Double?
        var displaySide: BodySide = .right
        var pedaling = false
        var strokeCount = 0
        var cadenceRPM: Double?
        var isRecording = false
        var recordedSeconds: Double = 0
        var averageBodyConfidence: Double = 0
    }

    let capture = CaptureService()
    private let estimator = PoseEstimator()
    private var smoother = LandmarkSmoother()
    private var strokeCounter = LiveStrokeCounter()

    private var recorder: VideoRecorder?
    private var recordedFrames: [FrameLandmarks] = []
    private var recordingStartPTS: Double?
    private var isRecording = false

    let updates: AsyncStream<LiveFrame>
    private let continuation: AsyncStream<LiveFrame>.Continuation

    init() {
        var continuation: AsyncStream<LiveFrame>.Continuation!
        updates = AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation = $0 }
        self.continuation = continuation
        capture.frameHandler = { [weak self] buffer in
            self?.handle(buffer)
        }
    }

    func configure() async throws {
        try await capture.configure()
    }

    func setRotationAngle(_ angle: CGFloat) {
        capture.setRotationAngle(angle)
    }

    func startCamera() {
        capture.start()
    }

    func stopCamera() {
        capture.stop()
    }

    func resetStrokeCounter() {
        capture.queue.async {
            self.strokeCounter.reset()
        }
    }

    func beginRecording(to url: URL) {
        capture.queue.async {
            guard !self.isRecording else { return }
            self.recorder = VideoRecorder(url: url)
            self.recordedFrames = []
            self.recordingStartPTS = nil
            self.isRecording = true
        }
    }

    func endRecording() async -> RecordingArtifacts? {
        let recorder: VideoRecorder? = await withCheckedContinuation { continuation in
            capture.queue.async {
                self.isRecording = false
                continuation.resume(returning: self.recorder)
            }
        }
        guard let recorder, let finished = await recorder.finish() else { return nil }
        let frames: [FrameLandmarks] = await withCheckedContinuation { continuation in
            capture.queue.async {
                let frames = self.recordedFrames
                self.recordedFrames = []
                self.recorder = nil
                continuation.resume(returning: frames)
            }
        }
        return RecordingArtifacts(
            videoURL: finished.url,
            series: LandmarkSeries(frames: frames),
            duration: finished.duration,
            width: finished.width,
            height: finished.height,
            startHostTime: finished.startHostTime
        )
    }

    // MARK: - Per-frame work (capture queue)

    private func handle(_ sampleBuffer: CMSampleBuffer) {
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
        let raw = estimator.estimate(sampleBuffer, timestamp: pts)

        var frame = LiveFrame()
        if let imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) {
            frame.bufferWidth = CVPixelBufferGetWidth(imageBuffer)
            frame.bufferHeight = CVPixelBufferGetHeight(imageBuffer)
        }

        if isRecording {
            if recordingStartPTS == nil { recordingStartPTS = pts }
            recorder?.append(sampleBuffer)
            let relative = pts - (recordingStartPTS ?? pts)
            // Raw landmarks go to the sidecar; offline analysis applies its
            // own zero-lag smoothing (§5.2).
            recordedFrames.append(FrameLandmarks(timestamp: relative, points: raw?.points ?? [:]))
            frame.isRecording = true
            frame.recordedSeconds = relative
        }

        if let raw {
            let smoothed = smoother.smooth(raw)
            frame.landmarks = smoothed

            let confidences = raw.points.values.map { Double($0.confidence) }
            frame.averageBodyConfidence = Geo.mean(confidences)

            // Live readouts use whichever side the model sees better this
            // frame. Angles are computed in pixel space — normalized
            // coordinates are anisotropic and would skew them.
            let side: BodySide = smoothed.confidence(.rightKnee) >= smoothed.confidence(.leftKnee) ? .right : .left
            frame.displaySide = side
            if frame.bufferWidth > 0, frame.bufferHeight > 0 {
                let pixelFrame = smoothed.scaled(x: Double(frame.bufferWidth), y: Double(frame.bufferHeight))
                frame.kneeAngle = AngleEngine.kneeAngle(pixelFrame, side: side)
                frame.torsoAngle = AngleEngine.torsoAngle(pixelFrame, side: side)
                frame.elbowAngle = AngleEngine.elbowAngle(pixelFrame, side: side)
            }

            // Stroke counting from the better ankle's smoothed vertical position.
            let ankleSide: BodySide = smoothed.confidence(.rightAnkle) >= smoothed.confidence(.leftAnkle) ? .right : .left
            if let ankle = smoothed.point(.ankle(ankleSide)) {
                strokeCounter.feed(y: ankle.y, t: pts)
            }
        }

        frame.pedaling = strokeCounter.pedaling
        frame.strokeCount = strokeCounter.strokeCount
        frame.cadenceRPM = strokeCounter.cadenceRPM

        continuation.yield(frame)
    }
}
