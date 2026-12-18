import Foundation
import SwiftData
import UIKit

/// Orchestrates the guided recording flow (§6.1): setup → countdown →
/// pedaling auto-detect → record N strokes → auto-stop → offline analysis →
/// persisted session.
@MainActor
@Observable
final class RecordingController {
    enum Phase: Equatable {
        case idle
        case configuring
        case setup
        case countdown(Int)
        case waitingForPedaling
        case recording(strokesDone: Int)
        case analyzing
        case failed(String)

        var isActive: Bool {
            switch self {
            case .idle, .failed: return false
            default: return true
            }
        }
    }

    private(set) var phase: Phase = .idle
    private(set) var live: PosePipeline.LiveFrame?
    private(set) var finishedSession: FitSession?
    private(set) var rotationAngle: CGFloat = 90

    let pipeline = PosePipeline()
    let motion = SetupAssistant()

    var viewMode: ViewMode = .side
    var targetStrokes = 15
    var countdownSeconds = 10

    private var profile: BikeProfile?
    private var discomfort: Set<DiscomfortTag> = []
    private weak var sensors: SensorService?
    private var modelContext: ModelContext?

    private var consumeTask: Task<Void, Never>?
    private var countdownTask: Task<Void, Never>?
    private var baselineStrokes = 0
    private var finishing = false

    func start(viewMode: ViewMode, profile: BikeProfile?, targetStrokes: Int,
               discomfort: Set<DiscomfortTag>, sensors: SensorService, context: ModelContext) async {
        guard phase == .idle || !phase.isActive else { return }
        self.viewMode = viewMode
        self.profile = profile
        self.targetStrokes = max(3, targetStrokes)
        self.discomfort = discomfort
        self.sensors = sensors
        self.modelContext = context
        finishedSession = nil
        finishing = false

        phase = .configuring
        do {
            try await pipeline.configure()
        } catch {
            phase = .failed(error.localizedDescription)
            return
        }

        rotationAngle = Self.currentRotationAngle()
        pipeline.setRotationAngle(rotationAngle)
        pipeline.startCamera()
        motion.start()
        sensors.autoReconnect(identifiers: profile?.pairedSensorIDs ?? [])

        consumeTask?.cancel()
        consumeTask = Task { [weak self] in
            guard let updates = self?.pipeline.updates else { return }
            for await frame in updates {
                guard let self, !Task.isCancelled else { return }
                self.handle(frame)
            }
        }
        phase = .setup
    }

    /// Rotation that makes capture buffers upright for the current interface
    /// orientation.
    private static func currentRotationAngle() -> CGFloat {
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
        switch scene?.interfaceOrientation {
        case .landscapeRight: return 0
        case .landscapeLeft: return 180
        case .portraitUpsideDown: return 270
        default: return 90
        }
    }

    func beginCountdown() {
        guard phase == .setup else { return }
        motion.stop()
        countdownTask = Task { [weak self] in
            guard let self else { return }
            for remaining in stride(from: self.countdownSeconds, through: 1, by: -1) {
                self.phase = .countdown(remaining)
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
            }
            self.pipeline.resetStrokeCounter()
            self.phase = .waitingForPedaling
        }
    }

    private func handle(_ frame: PosePipeline.LiveFrame) {
        live = frame
        switch phase {
        case .waitingForPedaling:
            guard frame.pedaling else { return }
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("recording-\(UUID().uuidString).mov")
            baselineStrokes = frame.strokeCount
            sensors?.beginCollecting()
            pipeline.beginRecording(to: url)
            phase = .recording(strokesDone: 0)
        case .recording:
            let done = max(0, frame.strokeCount - baselineStrokes)
            phase = .recording(strokesDone: done)
            if done >= targetStrokes, !finishing {
                finishing = true
                Task { await self.finishRecording() }
            }
        default:
            break
        }
    }

    /// Manual stop while recording (before N strokes are reached).
    func stopEarly() {
        guard case .recording = phase, !finishing else { return }
        finishing = true
        Task { await finishRecording() }
    }

    private func finishRecording() async {
        phase = .analyzing
        guard let artifacts = await pipeline.endRecording() else {
            phase = .failed("Recording failed — no video was written.")
            return
        }
        pipeline.stopCamera()
        let telemetry = sensors?.endCollecting(rebasedTo: artifacts.startHostTime) ?? TelemetrySeries()

        let crank = profile?.crankLengthMM ?? 172.5
        let input = AnalysisInput(
            series: artifacts.series,
            viewMode: viewMode,
            crankLengthMM: crank,
            riderHipWidthMM: profile?.riderHipWidthMM,
            videoWidth: Double(artifacts.width),
            videoHeight: Double(artifacts.height),
            nearSideHint: nil,
            telemetry: telemetry
        )
        let analysis = await Task.detached(priority: .userInitiated) {
            SessionAnalyzer.analyze(input)
        }.value

        guard let context = modelContext else {
            phase = .failed("Internal error: no model context.")
            return
        }
        do {
            let session = try SessionStore.persist(
                artifacts: artifacts,
                analysis: analysis,
                telemetry: telemetry,
                viewMode: viewMode,
                profile: profile,
                crankLengthMM: crank,
                discomfort: discomfort,
                context: context
            )
            finishedSession = session
            phase = .idle
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    func cancel() {
        countdownTask?.cancel()
        if case .recording = phase {
            Task {
                _ = await pipeline.endRecording()
                _ = sensors?.endCollecting(rebasedTo: 0)
            }
        }
        phase = .idle
        teardown()
    }

    func teardown() {
        consumeTask?.cancel()
        countdownTask?.cancel()
        motion.stop()
        pipeline.stopCamera()
    }
}
