import SwiftUI

/// Frame scrubber (§6.2): recorded video with skeleton overlay, per-frame
/// angle readouts, telemetry at the scrubbed timestamp, and jump-to-event
/// buttons. The trust feature — every reported number is verifiable by eye.
struct ScrubberView: View {
    let session: FitSession
    var playback: PlaybackController

    private var displaySide: BodySide {
        session.nearSide ?? .right
    }

    var body: some View {
        VStack(spacing: 10) {
            ZStack {
                PlayerLayerView(player: playback.player)
                SkeletonOverlayView(frame: playback.currentFrame,
                                    videoAspect: session.videoAspect)
            }
            .aspectRatio(max(session.videoAspect, 0.1), contentMode: .fit)
            .background(.black)
            .clipShape(RoundedRectangle(cornerRadius: 10))

            frameReadouts

            if let telemetry = playback.telemetry, !telemetry.isEmpty {
                TelemetryStripView(power: telemetry.value(.power, at: playback.currentTime),
                                   cadence: telemetry.value(.cadence, at: playback.currentTime),
                                   heartRate: telemetry.value(.heartRate, at: playback.currentTime))
            }

            HStack(spacing: 10) {
                Button {
                    playback.togglePlayback()
                } label: {
                    Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                        .frame(width: 26)
                }
                .buttonStyle(.bordered)

                Slider(
                    value: Binding(
                        get: { playback.currentTime },
                        set: { playback.seek(to: $0) }
                    ),
                    in: 0...max(playback.duration, 0.01)
                )
                Text(String(format: "%.2fs", playback.currentTime))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 44, alignment: .trailing)
            }

            eventJumpButtons
        }
    }

    private var availableKinds: [StrokeEvent.Kind] {
        StrokeEvent.Kind.allCases.filter { kind in
            session.events.contains { $0.kind == kind }
        }
    }

    private var eventJumpButtons: some View {
        HStack(spacing: 8) {
            ForEach(availableKinds, id: \.rawValue) { kind in
                HStack(spacing: 0) {
                    Button {
                        playback.jump(to: kind, forward: false)
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.caption2)
                    }
                    Text(kind.displayName)
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 6)
                    Button {
                        playback.jump(to: kind, forward: true)
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.caption2)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(.quaternary, in: Capsule())
            }
            Spacer()
        }
    }

    @ViewBuilder
    private var frameReadouts: some View {
        // Pixel space for angle math (normalized coordinates skew angles).
        if let frame = playback.currentFrame?.scaled(x: session.videoWidth, y: session.videoHeight) {
            HStack(spacing: 12) {
                switch session.viewMode {
                case .side:
                    readout("Knee", AngleEngine.kneeAngle(frame, side: displaySide), "°")
                    readout("Hip", AngleEngine.hipAngle(frame, side: displaySide), "°")
                    readout("Torso", AngleEngine.torsoAngle(frame, side: displaySide), "°")
                    readout("Elbow", AngleEngine.elbowAngle(frame, side: displaySide), "°")
                case .front:
                    readout("Knee L", AngleEngine.kneeAngle(frame, side: .left), "°")
                    readout("Knee R", AngleEngine.kneeAngle(frame, side: .right), "°")
                case .rear:
                    readout("Pelvis", AngleEngine.pelvisTilt(frame), "°")
                    readout("Shoulders", AngleEngine.shoulderTilt(frame), "°")
                }
                Spacer()
            }
        }
    }

    @ViewBuilder
    private func readout(_ label: String, _ value: Double?, _ unit: String) -> some View {
        if let value {
            VStack(spacing: 1) {
                Text(String(format: "%.0f%@", value, unit))
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                Text(label)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
