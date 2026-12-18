import AVFoundation
import Foundation

/// Drives the frame scrubber (§6.2): AVPlayer for the recorded video plus the
/// stored landmark series for per-frame overlay and angle readouts. This is
/// the trust feature — every reported number is verifiable by eye.
@MainActor
@Observable
final class PlaybackController {
    let player = AVPlayer()
    private(set) var duration: Double = 0
    private(set) var currentTime: Double = 0
    private(set) var isPlaying = false
    private(set) var series: LandmarkSeries?      // zero-lag smoothed for display
    private(set) var telemetry: TelemetrySeries?
    private(set) var loadError: String?

    private var timeObserver: Any?
    private var events: [StrokeEvent] = []

    func load(videoURL: URL, landmarksURL: URL, telemetryURL: URL?, events: [StrokeEvent]) async {
        self.events = events
        let asset = AVURLAsset(url: videoURL)
        if let assetDuration = try? await asset.load(.duration) {
            duration = assetDuration.seconds
        }
        player.replaceCurrentItem(with: AVPlayerItem(asset: asset))
        addTimeObserver()

        do {
            let raw = try await SessionStore.loadLandmarks(from: landmarksURL)
            let smoothed = await Task.detached(priority: .userInitiated) {
                OfflineSmoother.zeroLag(raw)
            }.value
            series = smoothed
        } catch {
            loadError = "Could not load landmark data: \(error.localizedDescription)"
        }
        if let telemetryURL {
            telemetry = await SessionStore.loadTelemetry(from: telemetryURL)
        }
    }

    private func addTimeObserver() {
        removeTimeObserver()
        let interval = CMTime(value: 1, timescale: 60)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.currentTime = time.seconds
                self.isPlaying = self.player.timeControlStatus == .playing
            }
        }
    }

    func removeTimeObserver() {
        if let observer = timeObserver {
            player.removeTimeObserver(observer)
            timeObserver = nil
        }
    }

    func teardown() {
        player.pause()
        removeTimeObserver()
    }

    var currentFrame: FrameLandmarks? {
        series?.frame(at: currentTime)
    }

    func seek(to time: Double) {
        currentTime = time
        let target = CMTime(seconds: max(0, min(time, duration)), preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func togglePlayback() {
        if player.timeControlStatus == .playing {
            player.pause()
            isPlaying = false
        } else {
            if duration > 0, currentTime >= duration - 0.05 {
                seek(to: 0)
            }
            player.play()
            isPlaying = true
        }
    }

    /// Jump to the next/previous stroke event of a kind (§6.2 BDC/TDC/3-o'clock buttons).
    func jump(to kind: StrokeEvent.Kind, forward: Bool) {
        let candidates = events.filter { $0.kind == kind }
        guard !candidates.isEmpty else { return }
        player.pause()
        isPlaying = false
        let epsilon = 0.02
        let target: StrokeEvent?
        if forward {
            target = candidates.first { $0.time > currentTime + epsilon } ?? candidates.first
        } else {
            target = candidates.last { $0.time < currentTime - epsilon } ?? candidates.last
        }
        if let target {
            seek(to: target.time)
        }
    }
}
