import Foundation

nonisolated struct AnalysisInput: Sendable {
    var series: LandmarkSeries          // raw (unsmoothed) recorded landmarks
    var viewMode: ViewMode
    var crankLengthMM: Double
    var riderHipWidthMM: Double?        // reference dimension for front/rear scaling
    var videoWidth: Double              // pixels
    var videoHeight: Double
    var nearSideHint: BodySide?
    var telemetry: TelemetrySeries = TelemetrySeries()
}

nonisolated struct AnalysisResult: Sendable {
    var metrics: [MetricResult] = []
    var events: [StrokeEvent] = []
    var strokeCount = 0
    var cadenceRPM: Double?
    var scalePxPerMM: Double?
    var nearSide: BodySide?
    var facing: Double = 1
    var avgPower: Double?
    var maxPower: Double?
    var avgHR: Double?
    var maxHR: Double?
    var warnings: [String] = []
}

/// The offline analysis pass (§3.1): stroke segmentation, per-stroke metric
/// extrema, aggregation, and px→mm scaling. Runs on recorded landmark series;
/// pure and synchronous so it is trivially testable with fixture data.
nonisolated enum SessionAnalyzer {
    static func analyze(_ input: AnalysisInput) -> AnalysisResult {
        var result = AnalysisResult()
        guard input.series.count >= 30 else {
            result.warnings.append("Recording too short to analyze.")
            return result
        }
        // Zero-lag smoothing for accuracy (live One Euro is causal and lags),
        // then into pixel space: angle math needs square pixels — normalized
        // coordinates are anisotropic (x/width vs. y/height) and skew angles.
        let series = OfflineSmoother.zeroLag(input.series)
            .pixelSpace(width: input.videoWidth, height: input.videoHeight)

        result.facing = facing(of: series)
        applyTelemetrySummary(input.telemetry, to: &result)

        switch input.viewMode {
        case .side:
            analyzeSide(series, input: input, result: &result)
        case .front:
            analyzeFront(series, input: input, result: &result)
        case .rear:
            analyzeRear(series, input: input, result: &result)
        }

        // Sensor crank cadence is authoritative over vision cadence (§5.8).
        if let sensorCadence = input.telemetry.average(.cadence), sensorCadence > 10 {
            result.cadenceRPM = sensorCadence
        }
        if let cadence = result.cadenceRPM {
            result.metrics.append(MetricResult(metric: .cadenceRPM, perStroke: [cadence]))
        }
        if result.strokeCount < 8, result.strokeCount > 0 {
            result.warnings.append("Only \(result.strokeCount) complete strokes detected — 8–10+ recommended for stable statistics.")
        }
        return result
    }

    // MARK: - Shared helpers

    /// +1 if the rider faces +x (shoulders ahead of hips), else -1.
    static func facing(of series: LandmarkSeries) -> Double {
        var deltas: [Double] = []
        for frame in series.frames {
            for side in BodySide.allCases {
                if let s = frame.point(.shoulder(side)), let h = frame.point(.hip(side)) {
                    deltas.append(s.x - h.x)
                }
            }
        }
        return Geo.mean(deltas) >= 0 ? 1 : -1
    }

    /// Near-side selection (§5.1): hint from setup, else the side whose
    /// leg landmarks Vision is more confident about.
    static func nearSide(of series: LandmarkSeries, hint: BodySide?) -> BodySide {
        if let hint { return hint }
        func legConfidence(_ side: BodySide) -> Double {
            series.averageConfidence(of: .hip(side))
                + series.averageConfidence(of: .knee(side))
                + series.averageConfidence(of: .ankle(side))
        }
        return legConfidence(.left) >= legConfidence(.right) ? .left : .right
    }

    private static func applyTelemetrySummary(_ telemetry: TelemetrySeries, to result: inout AnalysisResult) {
        result.avgPower = telemetry.average(.power)
        result.maxPower = telemetry.maximum(.power)
        result.avgHR = telemetry.average(.heartRate)
        result.maxHR = telemetry.maximum(.heartRate)
    }

    /// Value of `compute` at frame `index`, searching outward ±`radius` frames
    /// when the exact frame fails the confidence gate. The plan defines these
    /// metrics *at* their event frame (knee extension at BDC, §2.1) — not as a
    /// window extremum, which would measure "max extension" instead.
    private static func value(at index: Int, in frames: [FrameLandmarks], radius: Int = 3,
                              compute: (FrameLandmarks) -> Double?) -> Double? {
        for offset in 0...radius {
            for idx in [index + offset, index - offset] where frames.indices.contains(idx) {
                if let v = compute(frames[idx]) { return v }
            }
        }
        return nil
    }

    private static func appendMetric(_ metric: MetricID, values: [Double], unit: String? = nil,
                                     to result: inout AnalysisResult) {
        guard !values.isEmpty else { return }
        result.metrics.append(MetricResult(metric: metric, perStroke: values, unit: unit))
    }

    // MARK: - Side view (§2.1)

    private static func analyzeSide(_ series: LandmarkSeries, input: AnalysisInput, result: inout AnalysisResult) {
        let side = nearSide(of: series, hint: input.nearSideHint)
        result.nearSide = side
        let frames = series.frames

        let (t, ax, ay, validFraction) = series.filled(.ankle(side))
        guard validFraction > 0.4 else {
            result.warnings.append("Ankle landmark rarely detected — check framing and lighting.")
            return
        }
        let analysis = StrokeAnalyzer.analyze(t: t, ankleY: ay, ankleX: ax, facing: result.facing)
        result.events = analysis.events
        result.strokeCount = analysis.strokeCount
        result.cadenceRPM = analysis.cadenceRPM
        guard !analysis.strokes.isEmpty else {
            result.warnings.append("No pedal strokes detected in the recording.")
            return
        }

        // Pixel-to-mm scale from the ankle circle (radius = crank length,
        // §5.6). Fit on the *raw* landmarks: smoothing attenuates the circle
        // radius slightly, while the least-squares fit averages raw jitter out.
        let rawPx = input.series.pixelSpace(width: input.videoWidth, height: input.videoHeight)
        let anklePx = rawPx.frames.compactMap { $0.point(.ankle(side)) }
        if let fit = CircleFit.fit(anklePx),
           fit.radius > 20,
           fit.rmsResidual < 0.15 * fit.radius,
           input.crankLengthMM > 0 {
            result.scalePxPerMM = fit.radius / input.crankLengthMM
        } else {
            result.warnings.append("Could not derive mm scale from the ankle path — distance metrics reported in pixels.")
        }

        var kneeBDC: [Double] = []
        var kneeTDC: [Double] = []
        var hipTDC: [Double] = []
        var torso: [Double] = []
        var elbow: [Double] = []
        var kops: [Double] = []

        for stroke in analysis.strokes {
            if let v = value(at: stroke.startIndex, in: frames, compute: { AngleEngine.kneeAngle($0, side: side) }) {
                kneeBDC.append(v)
            }
            if let tdc = stroke.tdcIndex {
                if let v = value(at: tdc, in: frames, compute: { AngleEngine.kneeAngle($0, side: side) }) {
                    kneeTDC.append(v)
                }
                if let v = value(at: tdc, in: frames, compute: { AngleEngine.hipAngle($0, side: side) }) {
                    hipTDC.append(v)
                }
            }

            // Torso and elbow are posture angles — average across the stroke.
            var torsoSamples: [Double] = []
            var elbowSamples: [Double] = []
            for idx in stroke.startIndex...stroke.endIndex {
                if let v = AngleEngine.torsoAngle(frames[idx], side: side) { torsoSamples.append(v) }
                if let v = AngleEngine.elbowAngle(frames[idx], side: side) { elbowSamples.append(v) }
            }
            if !torsoSamples.isEmpty { torso.append(Geo.mean(torsoSamples)) }
            if !elbowSamples.isEmpty { elbow.append(Geo.mean(elbowSamples)) }

            // KOPS at the 3-o'clock frame: knee horizontal offset from the
            // ankle (pedal-spindle proxy), positive = knee ahead of spindle.
            if let o = stroke.threeOClockIndex,
               let knee = frames[o].point(.knee(side)),
               let ankle = frames[o].point(.ankle(side)) {
                let offsetPx = (knee.x - ankle.x) * result.facing
                if let scale = result.scalePxPerMM {
                    kops.append(offsetPx / scale)
                } else {
                    kops.append(offsetPx)
                }
            }
        }

        appendMetric(.kneeExtensionBDC, values: kneeBDC, to: &result)
        appendMetric(.kneeFlexionTDC, values: kneeTDC, to: &result)
        appendMetric(.hipAngleTDC, values: hipTDC, to: &result)
        appendMetric(.torsoAngle, values: torso, to: &result)
        appendMetric(.elbowAngle, values: elbow, to: &result)
        appendMetric(.kopsSetbackMM, values: kops, unit: result.scalePxPerMM == nil ? "px" : nil, to: &result)
    }

    // MARK: - Front view (§2.2)

    private static func analyzeFront(_ series: LandmarkSeries, input: AnalysisInput, result: inout AnalysisResult) {
        let strokeSide = nearSide(of: series, hint: nil)

        let (t, _, ay, validFraction) = series.filled(.ankle(strokeSide))
        guard validFraction > 0.3 else {
            result.warnings.append("Ankle landmark rarely detected — check framing.")
            return
        }
        let analysis = StrokeAnalyzer.analyze(t: t, ankleY: ay)
        result.events = analysis.events
        result.strokeCount = analysis.strokeCount
        result.cadenceRPM = analysis.cadenceRPM
        guard !analysis.strokes.isEmpty else {
            result.warnings.append("No pedal strokes detected in the recording.")
            return
        }

        result.scalePxPerMM = referenceScale(series, hipWidthMM: input.riderHipWidthMM)
        if result.scalePxPerMM == nil {
            result.warnings.append("Set rider hip width on the bike profile to get deviation metrics in mm (reported in pixels).")
        }
        let unit = result.scalePxPerMM == nil ? "px" : nil

        var perSideMeans: [BodySide: Double] = [:]
        for side in BodySide.allCases {
            let (_, kx, _, kneeValid) = series.filled(.knee(side))
            guard kneeValid > 0.4 else { continue }
            var maxDeviations: [Double] = []
            for stroke in analysis.strokes {
                let window = Array(kx[stroke.startIndex...stroke.endIndex])
                let mean = Geo.mean(window)
                guard var deviation = window.map({ abs($0 - mean) }).max() else { continue }
                if let scale = result.scalePxPerMM { deviation /= scale }
                maxDeviations.append(deviation)
            }
            guard !maxDeviations.isEmpty else { continue }
            perSideMeans[side] = Geo.mean(maxDeviations)
            appendMetric(side == .left ? .kneeLateralDeviationLeft : .kneeLateralDeviationRight,
                         values: maxDeviations, unit: unit, to: &result)
        }
        if let l = perSideMeans[.left], let r = perSideMeans[.right] {
            appendMetric(.kneeLateralAsymmetry, values: [abs(l - r)], unit: unit, to: &result)
        }
    }

    // MARK: - Rear view (§2.3)

    private static func analyzeRear(_ series: LandmarkSeries, input: AnalysisInput, result: inout AnalysisResult) {
        // Strokes from the ankle when visible; the hips themselves oscillate
        // with the stroke and are the most robust rear-view landmarks (§5.1),
        // so fall back to hip-Y periodicity.
        let ankleSide = nearSide(of: series, hint: nil)
        var (t, _, driverY, validFraction) = series.filled(.ankle(ankleSide))
        if validFraction < 0.3 {
            (t, _, driverY, validFraction) = series.filled(.leftHip)
        }
        guard validFraction > 0.3 else {
            result.warnings.append("Too few confident landmarks in the rear view.")
            return
        }
        let analysis = StrokeAnalyzer.analyze(t: t, ankleY: driverY)
        result.events = analysis.events
        result.strokeCount = analysis.strokeCount
        result.cadenceRPM = analysis.cadenceRPM
        guard !analysis.strokes.isEmpty else {
            result.warnings.append("No pedal strokes detected in the recording.")
            return
        }

        result.scalePxPerMM = referenceScale(series, hipWidthMM: input.riderHipWidthMM)
        if result.scalePxPerMM == nil {
            result.warnings.append("Set rider hip width on the bike profile to get rocking metrics in mm (reported in pixels).")
        }
        let unit = result.scalePxPerMM == nil ? "px" : nil

        // Hip rocking: per-stroke peak-to-peak vertical oscillation per hip.
        for side in BodySide.allCases {
            let (_, _, hy, hipValid) = series.filled(.hip(side))
            guard hipValid > 0.4 else { continue }
            var amplitudes: [Double] = []
            for stroke in analysis.strokes {
                let window = Array(hy[stroke.startIndex...stroke.endIndex])
                guard let lo = window.min(), let hi = window.max() else { continue }
                var amplitude = hi - lo
                if let scale = result.scalePxPerMM { amplitude /= scale }
                amplitudes.append(amplitude)
            }
            guard !amplitudes.isEmpty else { continue }
            appendMetric(side == .left ? .hipRockingLeft : .hipRockingRight,
                         values: amplitudes, unit: unit, to: &result)
        }

        // Pelvis / shoulder line tilt oscillation range per stroke.
        for (metric, tilt) in [(MetricID.pelvisTiltRange, AngleEngine.pelvisTilt),
                               (MetricID.shoulderTiltRange, AngleEngine.shoulderTilt)] {
            var ranges: [Double] = []
            for stroke in analysis.strokes {
                var samples: [Double] = []
                for idx in stroke.startIndex...stroke.endIndex {
                    if let v = tilt(series.frames[idx], FrameLandmarks.defaultMinConfidence) {
                        samples.append(v)
                    }
                }
                if let lo = samples.min(), let hi = samples.max(), samples.count >= 5 {
                    ranges.append(hi - lo)
                }
            }
            appendMetric(metric, values: ranges, to: &result)
        }
    }

    /// Front/rear px→mm scale from the hip-to-hip pixel distance vs. the
    /// rider's entered hip width (§5.6 reference-dimension approach).
    /// Expects a pixel-space series.
    private static func referenceScale(_ series: LandmarkSeries, hipWidthMM: Double?) -> Double? {
        guard let hipWidthMM, hipWidthMM > 0 else { return nil }
        var distances: [Double] = []
        for frame in series.frames {
            guard let l = frame.point(.leftHip), let r = frame.point(.rightHip) else { continue }
            let dx = l.x - r.x
            let dy = l.y - r.y
            distances.append(sqrt(dx * dx + dy * dy))
        }
        guard distances.count >= 30 else { return nil }
        let px = Geo.median(distances)
        guard px > 10 else { return nil }
        return px / hipWidthMM
    }
}
