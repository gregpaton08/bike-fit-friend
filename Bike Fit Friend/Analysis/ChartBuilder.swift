import Foundation

/// Builds plottable data for the results-screen charts (§6.2) from a recorded
/// landmark series. Pure functions so chart data can be computed off-main.
nonisolated enum ChartBuilder {
    // MARK: - Front view: knee path envelope

    struct KneePathPoint: Identifiable, Sendable {
        let id: Int
        let side: BodySide
        let strokeIndex: Int
        /// Lateral deviation from the stroke-mean knee X (mm when scaled, else px).
        let deviation: Double
        /// Knee height as a fraction of the stroke's vertical range (0 = lowest).
        let height: Double

        var seriesKey: String { "\(side.rawValue) \(strokeIndex)" }
    }

    static func kneePaths(series: LandmarkSeries, videoWidth: Double, videoHeight: Double,
                          scalePxPerMM: Double?) -> [KneePathPoint] {
        let smoothed = OfflineSmoother.zeroLag(series).pixelSpace(width: videoWidth, height: videoHeight)
        let strokeSide = SessionAnalyzer.nearSide(of: smoothed, hint: nil)
        let (t, _, ay, valid) = smoothed.filled(.ankle(strokeSide))
        guard valid > 0.3 else { return [] }
        let analysis = StrokeAnalyzer.analyze(t: t, ankleY: ay)
        guard !analysis.strokes.isEmpty else { return [] }

        var points: [KneePathPoint] = []
        var nextID = 0
        for side in BodySide.allCases {
            let (_, kx, ky, kneeValid) = smoothed.filled(.knee(side))
            guard kneeValid > 0.4 else { continue }
            // Cap at 8 strokes so the plot stays readable.
            for (strokeIndex, stroke) in analysis.strokes.prefix(8).enumerated() {
                let xs = Array(kx[stroke.startIndex...stroke.endIndex])
                let ys = Array(ky[stroke.startIndex...stroke.endIndex])
                guard let yMin = ys.min(), let yMax = ys.max(), yMax > yMin else { continue }
                let mean = Geo.mean(xs)
                for i in xs.indices {
                    var deviation = xs[i] - mean
                    if let scale = scalePxPerMM { deviation /= scale }
                    points.append(KneePathPoint(
                        id: nextID,
                        side: side,
                        strokeIndex: strokeIndex,
                        deviation: deviation,
                        height: (ys[i] - yMin) / (yMax - yMin)
                    ))
                    nextID += 1
                }
            }
        }
        return points
    }

    // MARK: - Rear view: oscillation traces

    struct TracePoint: Identifiable, Sendable {
        let id: Int
        let time: Double
        let value: Double
        let series: String
    }

    /// Demeaned hip-Y traces (mm when scaled, else px) for left/right hips.
    static func hipOscillation(series: LandmarkSeries, videoWidth: Double, videoHeight: Double,
                               scalePxPerMM: Double?) -> [TracePoint] {
        let smoothed = OfflineSmoother.zeroLag(series).pixelSpace(width: videoWidth, height: videoHeight)
        var points: [TracePoint] = []
        var nextID = 0
        for side in BodySide.allCases {
            let (t, _, hy, valid) = smoothed.filled(.hip(side))
            guard valid > 0.4 else { continue }
            let px = hy
            let mean = Geo.mean(px)
            for i in px.indices {
                var value = px[i] - mean
                if let scale = scalePxPerMM { value /= scale }
                points.append(TracePoint(id: nextID, time: t[i], value: value,
                                         series: side == .left ? "Left hip" : "Right hip"))
                nextID += 1
            }
        }
        return points
    }

    /// Signed pelvis tilt trace in degrees. Tilt is computed in pixel space —
    /// angles on normalized coordinates would be distorted by the aspect ratio.
    static func pelvisTiltTrace(series: LandmarkSeries, videoWidth: Double, videoHeight: Double) -> [TracePoint] {
        let smoothed = OfflineSmoother.zeroLag(series).pixelSpace(width: videoWidth, height: videoHeight)
        var points: [TracePoint] = []
        var nextID = 0
        for frame in smoothed.frames {
            guard let tilt = AngleEngine.pelvisTilt(frame) else { continue }
            points.append(TracePoint(id: nextID, time: frame.timestamp, value: tilt, series: "Pelvis tilt"))
            nextID += 1
        }
        return points
    }
}
