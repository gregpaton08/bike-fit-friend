import SwiftData
import SwiftUI

/// The camera screen for a recording session: setup assistant overlays first
/// (level + yaw guide + checklist), then the guided countdown → auto-detect →
/// record → analyze flow (§6.1). One camera session backs all phases.
struct CaptureFlowView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(SensorService.self) private var sensors
    @Environment(\.dismiss) private var dismiss

    let profile: BikeProfile?
    let mode: ViewMode
    let targetStrokes: Int
    let countdownSeconds: Int
    let discomfort: Set<DiscomfortTag>
    /// Wizard hook: called with the saved session. When `dismissOnFinish` the
    /// view pops instead of pushing the results screen.
    var onFinished: ((FitSession) -> Void)?
    var dismissOnFinish = false

    @State private var controller = RecordingController()
    @State private var checkedItems: Set<Int> = []
    @State private var showChecklist = true
    @State private var resultsSession: FitSession?

    private var videoAspect: CGFloat {
        if let live = controller.live, live.bufferWidth > 0, live.bufferHeight > 0 {
            return CGFloat(live.bufferWidth) / CGFloat(live.bufferHeight)
        }
        return 9.0 / 16.0
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            CameraPreviewView(session: controller.pipeline.capture.session,
                              rotationAngle: controller.rotationAngle)
                .ignoresSafeArea()
            SkeletonOverlayView(frame: controller.live?.landmarks, videoAspect: videoAspect)
                .ignoresSafeArea()

            switch controller.phase {
            case .idle, .configuring:
                ProgressView("Starting camera…")
                    .tint(.white)
                    .foregroundStyle(.white)
            case .setup:
                setupOverlay
            case .countdown(let seconds):
                countdownOverlay(seconds)
            case .waitingForPedaling:
                waitingOverlay
            case .recording(let done):
                recordingOverlay(done)
            case .analyzing:
                analyzingOverlay
            case .failed(let message):
                failureOverlay(message)
            }
        }
        .navigationTitle("\(mode.title) view")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.black.opacity(0.4), for: .navigationBar)
        .task {
            await controller.start(viewMode: mode, profile: profile, targetStrokes: targetStrokes,
                                   discomfort: discomfort, sensors: sensors, context: modelContext)
            controller.countdownSeconds = countdownSeconds
        }
        .onDisappear {
            controller.teardown()
        }
        .onChange(of: controller.finishedSession) { _, session in
            guard let session else { return }
            onFinished?(session)
            if dismissOnFinish {
                dismiss()
            } else {
                resultsSession = session
            }
        }
        .navigationDestination(item: $resultsSession) { session in
            ResultsView(session: session)
        }
    }

    // MARK: - Setup phase (§4)

    private var setupOverlay: some View {
        ZStack {
            yawGuide

            VStack {
                HStack(alignment: .top) {
                    LevelIndicatorView(rollDeg: controller.motion.rollDeg,
                                       pitchDeg: controller.motion.pitchDeg,
                                       tolerance: controller.motion.toleranceDeg)
                    Spacer()
                    sensorChips
                }
                .padding()

                Spacer()

                if showChecklist {
                    checklistCard
                        .padding(.horizontal)
                }

                startButton
                    .padding()
            }
        }
    }

    private var yawGuide: some View {
        // Yaw alignment guides (§4.2): axle line for side view, centerline
        // for front/rear (plus a bar-height guide for front).
        GeometryReader { geo in
            let guideColor = Color.yellow.opacity(0.75)
            switch mode {
            case .side:
                Path { path in
                    path.move(to: CGPoint(x: 0, y: geo.size.height * 0.62))
                    path.addLine(to: CGPoint(x: geo.size.width, y: geo.size.height * 0.62))
                }
                .stroke(guideColor, style: StrokeStyle(lineWidth: 1.5, dash: [8, 6]))
            case .front, .rear:
                Path { path in
                    path.move(to: CGPoint(x: geo.size.width / 2, y: 0))
                    path.addLine(to: CGPoint(x: geo.size.width / 2, y: geo.size.height))
                    if mode == .front {
                        path.move(to: CGPoint(x: 0, y: geo.size.height * 0.45))
                        path.addLine(to: CGPoint(x: geo.size.width, y: geo.size.height * 0.45))
                    }
                }
                .stroke(guideColor, style: StrokeStyle(lineWidth: 1.5, dash: [8, 6]))
            }
        }
        .allowsHitTesting(false)
    }

    private var checklistCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Setup checklist")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button {
                    showChecklist = false
                } label: {
                    Image(systemName: "chevron.down")
                }
            }
            Text(mode.yawGuideInstruction)
                .font(.caption)
                .foregroundStyle(.secondary)
            ForEach(Array(mode.checklist.enumerated()), id: \.offset) { index, item in
                Button {
                    if checkedItems.contains(index) {
                        checkedItems.remove(index)
                    } else {
                        checkedItems.insert(index)
                    }
                } label: {
                    Label(item, systemImage: checkedItems.contains(index) ? "checkmark.circle.fill" : "circle")
                        .font(.caption)
                        .foregroundStyle(checkedItems.contains(index) ? .green : .primary)
                        .multilineTextAlignment(.leading)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
    }

    private var checklistComplete: Bool { checkedItems.count == mode.checklist.count }

    private var startButton: some View {
        VStack(spacing: 6) {
            if !showChecklist {
                Button("Show checklist") { showChecklist = true }
                    .font(.caption)
                    .tint(.white)
            }
            Button {
                controller.beginCountdown()
            } label: {
                Label(controller.motion.isLevel && checklistComplete ? "Start recording" : "Start anyway",
                      systemImage: "record.circle")
                    .font(.headline)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 10)
            }
            .buttonStyle(.borderedProminent)
            .tint(controller.motion.isLevel && checklistComplete ? .green : .orange)

            if !controller.motion.isLevel {
                Text("Level the phone for accurate angles")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }

    private var sensorChips: some View {
        VStack(alignment: .trailing, spacing: 6) {
            TelemetryStripView(power: sensors.liveValue(.power),
                               cadence: sensors.liveValue(.cadence),
                               heartRate: sensors.liveValue(.heartRate))
            if sensors.connectedCount > 0 {
                Label("\(sensors.connectedCount) sensor\(sensors.connectedCount == 1 ? "" : "s")",
                      systemImage: "antenna.radiowaves.left.and.right")
                    .font(.caption2)
                    .foregroundStyle(.green)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.black.opacity(0.55), in: Capsule())
            }
        }
    }

    // MARK: - Countdown / waiting / recording phases

    private func countdownOverlay(_ seconds: Int) -> some View {
        VStack(spacing: 12) {
            Text("\(seconds)")
                .font(.system(size: 110, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .contentTransition(.numericText(countsDown: true))
            Text("Mount up — recording starts when you pedal")
                .font(.headline)
                .foregroundStyle(.white.opacity(0.85))
            cancelButton
        }
    }

    private var waitingOverlay: some View {
        VStack {
            Spacer()
            VStack(spacing: 8) {
                Label("Start pedaling", systemImage: "figure.outdoor.cycle")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
                Text("Recording begins automatically when a steady stroke is detected")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.8))
                cancelButton
            }
            .padding(20)
            .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 16))
            .padding(.bottom, 30)
        }
    }

    private func recordingOverlay(_ strokesDone: Int) -> some View {
        VStack {
            HStack {
                Label("REC", systemImage: "record.circle.fill")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.red)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.black.opacity(0.55), in: Capsule())
                Spacer()
                sensorChips
            }
            .padding()

            Spacer()

            VStack(spacing: 10) {
                liveReadouts
                ProgressView(value: Double(strokesDone), total: Double(targetStrokes)) {
                    Text("Stroke \(min(strokesDone, targetStrokes)) of \(targetStrokes)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                }
                .tint(.green)
                Button("Stop early") {
                    controller.stopEarly()
                }
                .font(.caption)
                .tint(.white)
            }
            .padding(16)
            .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 16))
            .padding()
        }
    }

    private var liveReadouts: some View {
        HStack(spacing: 14) {
            if let knee = controller.live?.kneeAngle {
                readout("Knee", String(format: "%.0f°", knee))
            }
            if mode == .side, let torso = controller.live?.torsoAngle {
                readout("Torso", String(format: "%.0f°", torso))
            }
            if let cadence = controller.live?.cadenceRPM {
                readout("Cadence", String(format: "%.0f rpm", cadence))
            }
        }
    }

    private func readout(_ label: String, _ value: String) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.headline.monospacedDigit())
                .foregroundStyle(.white)
            Text(label)
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.7))
        }
    }

    private var analyzingOverlay: some View {
        VStack(spacing: 12) {
            ProgressView()
                .tint(.white)
                .controlSize(.large)
            Text("Analyzing strokes…")
                .font(.headline)
                .foregroundStyle(.white)
        }
        .padding(28)
        .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 16))
    }

    private func failureOverlay(_ message: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.largeTitle)
                .foregroundStyle(.orange)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
            Button("Close") { dismiss() }
                .buttonStyle(.borderedProminent)
        }
        .padding(24)
        .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 16))
        .padding()
    }

    private var cancelButton: some View {
        Button("Cancel") {
            controller.cancel()
            dismiss()
        }
        .font(.caption)
        .tint(.white.opacity(0.8))
    }
}
