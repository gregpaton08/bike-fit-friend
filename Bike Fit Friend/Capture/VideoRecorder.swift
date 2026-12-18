import AVFoundation
import Foundation

/// Writes camera sample buffers to an H.264 .mov file. Fed from the capture
/// queue; sharing the buffers with the pose path guarantees landmark
/// timestamps align exactly with video frame timestamps.
nonisolated final class VideoRecorder: @unchecked Sendable {
    let url: URL
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private(set) var width = 0
    private(set) var height = 0
    private(set) var startPTS: CMTime?
    private var lastPTS: CMTime?
    private var failed = false

    init(url: URL) {
        self.url = url
    }

    /// Appends one frame, lazily creating the writer from the first buffer's
    /// format. Frames are dropped (not queued) if the writer falls behind —
    /// real-time capture must not block.
    func append(_ sampleBuffer: CMSampleBuffer) {
        guard !failed else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)

        if writer == nil {
            guard let format = CMSampleBufferGetFormatDescription(sampleBuffer) else { return }
            let dims = CMVideoFormatDescriptionGetDimensions(format)
            width = Int(dims.width)
            height = Int(dims.height)
            do {
                let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
                let settings: [String: Any] = [
                    AVVideoCodecKey: AVVideoCodecType.h264,
                    AVVideoWidthKey: width,
                    AVVideoHeightKey: height,
                    AVVideoCompressionPropertiesKey: [
                        AVVideoAverageBitRateKey: 12_000_000,
                        AVVideoExpectedSourceFrameRateKey: 60,
                    ],
                ]
                let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
                input.expectsMediaDataInRealTime = true
                guard writer.canAdd(input) else {
                    failed = true
                    return
                }
                writer.add(input)
                guard writer.startWriting() else {
                    failed = true
                    return
                }
                writer.startSession(atSourceTime: pts)
                self.writer = writer
                self.input = input
                startPTS = pts
            } catch {
                failed = true
                return
            }
        }

        guard let input, input.isReadyForMoreMediaData else { return }
        if input.append(sampleBuffer) {
            lastPTS = pts
        }
    }

    struct Finished: Sendable {
        var url: URL
        var duration: Double
        var width: Int
        var height: Int
        /// Host-clock time (seconds) of the first recorded frame; telemetry
        /// timestamps are rebased against this.
        var startHostTime: Double
    }

    func finish() async -> Finished? {
        guard let writer, let input, let start = startPTS, !failed, writer.status == .writing else {
            writer?.cancelWriting()
            return nil
        }
        input.markAsFinished()
        if let last = lastPTS {
            writer.endSession(atSourceTime: last)
        }
        await writer.finishWriting()
        guard writer.status == .completed else { return nil }
        let duration = ((lastPTS ?? start) - start).seconds
        return Finished(url: url, duration: duration, width: width, height: height, startHostTime: start.seconds)
    }
}
