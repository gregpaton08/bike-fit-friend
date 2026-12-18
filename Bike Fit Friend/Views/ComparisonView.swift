import SwiftUI

/// Before/after comparison (§6.3): metric delta table plus a stroke-aligned
/// ghost overlay of the two skeletons.
struct ComparisonView: View {
    let before: FitSession
    let after: FitSession

    @State private var ghostBefore: GhostData?
    @State private var ghostAfter: GhostData?
    @State private var phase = 0.0

    /// Pre-extracted middle stroke of a session for phase-aligned display.
    struct GhostData: Sendable {
        var frames: [FrameLandmarks]

        func frame(at phase: Double) -> FrameLandmarks? {
            guard !frames.isEmpty else { return nil }
            let index = min(frames.count - 1, Int(phase * Double(frames.count - 1)))
            return frames[index]
        }
    }

    private var deltas: [MetricDelta] {
        ComparisonEngine.compare(before: before.metrics, after: after.metrics)
    }

    var body: some View {
        List {
            if ComparisonEngine.effortMismatch(powerA: before.avgPower, powerB: after.avgPower) {
                Section {
                    Label("These sessions were recorded at substantially different power — angles aren't directly comparable.",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }

            Section {
                header
            }

            Section("Metric changes") {
                ForEach(deltas) { delta in
                    deltaRow(delta)
                }
            }

            Section {
                ghostOverlay
            } header: {
                Text("Ghost overlay")
            } footer: {
                Text("Both sessions at the same stroke phase — before in orange, after in green. Drag to sweep the stroke.")
            }
        }
        .navigationTitle("Compare")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            ghostBefore = await Self.loadGhost(for: before)
            ghostAfter = await Self.loadGhost(for: after)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            labeledDate("Before", before, color: .orange)
            labeledDate("After", after, color: .green)
        }
    }

    private func labeledDate(_ label: String, _ session: FitSession, color: Color) -> some View {
        HStack(spacing: 8) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(label)
                .font(.caption.weight(.semibold))
                .frame(width: 44, alignment: .leading)
            Text(session.date.formatted(date: .abbreviated, time: .shortened))
                .font(.caption)
            if let note = session.adjustmentNote, !note.isEmpty {
                Text("· \(note)")
                    .font(.caption)
                    .foregroundStyle(.blue)
            }
            Spacer()
            if let power = session.avgPower {
                Text(String(format: "%.0f W", power))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func deltaRow(_ delta: MetricDelta) -> some View {
        HStack {
            Text(delta.metric.displayName)
                .font(.caption)
            Spacer()
            Text(delta.before.map(\.formattedValue) ?? "—")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            Image(systemName: "arrow.right")
                .font(.caption2)
                .foregroundStyle(.tertiary)
            Text(delta.after.map(\.formattedValue) ?? "—")
                .font(.caption.monospacedDigit())
            if let change = delta.delta, abs(change) >= 0.05 {
                Text(String(format: "%+.1f", change))
                    .font(.caption2.weight(.bold).monospacedDigit())
                    .foregroundStyle(.blue)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(.blue.opacity(0.12), in: Capsule())
            }
        }
    }

    @ViewBuilder
    private var ghostOverlay: some View {
        if let ghostBefore, let ghostAfter {
            VStack(spacing: 10) {
                ZStack {
                    Color.black
                    SkeletonOverlayView(
                        frame: ghostAfter.frame(at: phase),
                        ghost: ghostBefore.frame(at: phase),
                        videoAspect: after.videoAspect
                    )
                }
                .aspectRatio(max(after.videoAspect, 0.1), contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 10))

                HStack {
                    Text("Stroke phase")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Slider(value: $phase, in: 0...1)
                }
            }
            .padding(.vertical, 4)
        } else {
            ProgressView("Loading stroke data…")
                .frame(maxWidth: .infinity)
                .padding()
        }
    }

    /// Loads one representative (middle) stroke's frames, BDC to BDC, so both
    /// sessions can be swept by normalized phase (stroke-aligned via BDC).
    nonisolated private static func loadGhost(for session: FitSession) async -> GhostData? {
        guard let raw = try? await SessionStore.loadLandmarks(from: session.landmarksURL) else { return nil }
        let smoothed = OfflineSmoother.zeroLag(raw)
        let side = session.nearSide ?? SessionAnalyzer.nearSide(of: smoothed, hint: nil)
        let (t, _, ay, valid) = smoothed.filled(.ankle(side))
        guard valid > 0.3 else { return nil }
        let analysis = StrokeAnalyzer.analyze(t: t, ankleY: ay)
        guard !analysis.strokes.isEmpty else { return nil }
        let stroke = analysis.strokes[analysis.strokes.count / 2]
        return GhostData(frames: Array(smoothed.frames[stroke.startIndex...stroke.endIndex]))
    }
}
