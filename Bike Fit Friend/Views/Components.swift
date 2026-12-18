import AVFoundation
import SwiftUI

// MARK: - Camera preview

struct CameraPreviewView: UIViewRepresentable {
    let session: AVCaptureSession
    var rotationAngle: CGFloat?

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspect
        return view
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {
        if let rotationAngle,
           let connection = uiView.previewLayer.connection,
           connection.isVideoRotationAngleSupported(rotationAngle) {
            connection.videoRotationAngle = rotationAngle
        }
    }
}

// MARK: - Video playback layer

struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer

    final class PlayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    func makeUIView(context: Context) -> PlayerView {
        let view = PlayerView()
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspect
        return view
    }

    func updateUIView(_ uiView: PlayerView, context: Context) {
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
    }
}

// MARK: - Skeleton overlay (Canvas)

struct SkeletonOverlayView: View {
    var frame: FrameLandmarks?
    var ghost: FrameLandmarks?
    /// Video width / height. The overlay assumes aspect-fit (letterboxed)
    /// rendering underneath, matching `.resizeAspect`.
    var videoAspect: CGFloat
    var minConfidence: Float = FrameLandmarks.defaultMinConfidence
    var color: Color = .green
    var ghostColor: Color = .orange

    var body: some View {
        Canvas { context, size in
            let rect = Self.fittedRect(aspect: videoAspect, in: size)
            guard rect.width > 0 else { return }
            if let ghost {
                draw(ghost, in: rect, context: &context, color: ghostColor, opacity: 0.55)
            }
            if let frame {
                draw(frame, in: rect, context: &context, color: color, opacity: 1)
            }
        }
        .allowsHitTesting(false)
    }

    static func fittedRect(aspect: CGFloat, in size: CGSize) -> CGRect {
        guard aspect > 0, size.width > 0, size.height > 0 else { return .zero }
        let viewAspect = size.width / size.height
        if viewAspect > aspect {
            let width = size.height * aspect
            return CGRect(x: (size.width - width) / 2, y: 0, width: width, height: size.height)
        } else {
            let height = size.width / aspect
            return CGRect(x: 0, y: (size.height - height) / 2, width: size.width, height: height)
        }
    }

    private func draw(_ landmarks: FrameLandmarks, in rect: CGRect,
                      context: inout GraphicsContext, color: Color, opacity: Double) {
        // Vision coordinates are y-up; SwiftUI is y-down — flip on mapping.
        func point(_ joint: BodyJoint) -> CGPoint? {
            guard let p = landmarks.points[joint], p.confidence >= minConfidence else { return nil }
            return CGPoint(x: rect.minX + CGFloat(p.x) * rect.width,
                           y: rect.minY + (1 - CGFloat(p.y)) * rect.height)
        }

        var bones = Path()
        for (a, b) in Skeleton.bones {
            guard let pa = point(a), let pb = point(b) else { continue }
            bones.move(to: pa)
            bones.addLine(to: pb)
        }
        context.stroke(bones, with: .color(color.opacity(0.9 * opacity)),
                       style: StrokeStyle(lineWidth: 3, lineCap: .round))

        for joint in BodyJoint.allCases {
            guard let p = point(joint) else { continue }
            context.fill(Path(ellipseIn: CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8)),
                         with: .color(.white.opacity(0.9 * opacity)))
        }
    }
}

// MARK: - Telemetry chips

struct TelemetryStripView: View {
    var power: Double?
    var cadence: Double?
    var heartRate: Double?

    var body: some View {
        HStack(spacing: 8) {
            chip("bolt.fill", power, "W", .yellow)
            chip("arrow.triangle.2.circlepath", cadence, "rpm", .cyan)
            chip("heart.fill", heartRate, "bpm", .red)
        }
    }

    @ViewBuilder
    private func chip(_ icon: String, _ value: Double?, _ unit: String, _ tint: Color) -> some View {
        if let value {
            Label(String(format: "%.0f %@", value, unit), systemImage: icon)
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(tint)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(.black.opacity(0.55), in: Capsule())
        }
    }
}

// MARK: - Metric status styling

extension MetricStatus {
    var color: Color {
        switch self {
        case .inRange: return .green
        case .below, .above: return .orange
        case .reference: return .secondary
        }
    }

    var label: String {
        switch self {
        case .inRange: return "In range"
        case .below: return "Below"
        case .above: return "Above"
        case .reference: return "Reference"
        }
    }
}

struct MetricRowView: View {
    let metric: MetricResult

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(metric.metric.displayName)
                    .font(.subheadline)
                Text("Target: \(metric.metric.targetText)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(metric.formattedValue)
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                Text(metric.status.label)
                    .font(.caption2.weight(.medium))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(metric.status.color.opacity(0.18), in: Capsule())
                    .foregroundStyle(metric.status.color)
            }
        }
    }
}

struct RecommendationCardView: View {
    let recommendation: Recommendation

    private var icon: String {
        switch recommendation.severity {
        case .warning: return "exclamationmark.triangle.fill"
        case .suggestion: return "wrench.and.screwdriver.fill"
        case .info: return "info.circle.fill"
        }
    }

    private var tint: Color {
        switch recommendation.severity {
        case .warning: return .orange
        case .suggestion: return .blue
        case .info: return .secondary
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(recommendation.title, systemImage: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(tint)
            Text(recommendation.detail)
                .font(.caption)
                .foregroundStyle(.primary)
            Text("Measured \(recommendation.measuredText) · target \(recommendation.targetText)")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Bubble level (§4.1)

struct LevelIndicatorView: View {
    let rollDeg: Double
    let pitchDeg: Double
    let tolerance: Double

    private func color(_ value: Double) -> Color {
        abs(value) <= tolerance ? .green : (abs(value) <= 3 ? .yellow : .red)
    }

    var body: some View {
        HStack(spacing: 16) {
            // Roll: rotating horizon line.
            ZStack {
                Circle()
                    .strokeBorder(.white.opacity(0.5), lineWidth: 1)
                Rectangle()
                    .fill(color(rollDeg))
                    .frame(height: 3)
                    .padding(.horizontal, 5)
                    .rotationEffect(.degrees(-rollDeg))
            }
            .frame(width: 56, height: 56)

            VStack(alignment: .leading, spacing: 6) {
                gaugeRow("Roll", rollDeg)
                gaugeRow("Pitch", pitchDeg)
            }
        }
        .padding(12)
        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
    }

    private func gaugeRow(_ label: String, _ value: Double) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.white.opacity(0.8))
                .frame(width: 38, alignment: .leading)
            Text(String(format: "%+.1f°", value))
                .font(.caption.weight(.bold).monospacedDigit())
                .foregroundStyle(color(value))
            Image(systemName: abs(value) <= tolerance ? "checkmark.circle.fill" : "circle")
                .font(.caption)
                .foregroundStyle(color(value))
        }
    }
}
