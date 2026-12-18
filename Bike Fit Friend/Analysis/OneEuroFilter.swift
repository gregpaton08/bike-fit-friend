import Foundation

/// One Euro filter (Casiez et al.) — adaptive low-pass: heavy smoothing at low
/// speeds (kills Vision landmark jitter), light smoothing at high speeds (keeps
/// up with ~90rpm pedal motion). §5.2 of plan.md.
nonisolated struct OneEuroFilter: Sendable {
    var minCutoff: Double
    var beta: Double
    var dCutoff: Double

    private var lastTime: Double?
    private var lastValue: Double?
    private var lastDerivative: Double = 0

    /// Defaults tuned for ~90rpm pedaling in normalized coordinates at 60fps:
    /// amplitude preserved (~1%), frame jitter roughness cut ~63%, ~2 frames
    /// of lag (verified against synthetic signals in the test suite).
    init(minCutoff: Double = 2.0, beta: Double = 5.0, dCutoff: Double = 1.0) {
        self.minCutoff = minCutoff
        self.beta = beta
        self.dCutoff = dCutoff
    }

    var timeOfLastSample: Double? { lastTime }

    private static func alpha(cutoff: Double, dt: Double) -> Double {
        let tau = 1 / (2 * .pi * cutoff)
        return 1 / (1 + tau / dt)
    }

    mutating func filter(_ value: Double, at time: Double) -> Double {
        guard let lt = lastTime, let lv = lastValue, time > lt else {
            lastTime = time
            lastValue = value
            lastDerivative = 0
            return value
        }
        let dt = time - lt
        let rawDerivative = (value - lv) / dt
        let aD = Self.alpha(cutoff: dCutoff, dt: dt)
        let derivative = aD * rawDerivative + (1 - aD) * lastDerivative
        let cutoff = minCutoff + beta * abs(derivative)
        let a = Self.alpha(cutoff: cutoff, dt: dt)
        let filtered = a * value + (1 - a) * lv

        lastTime = time
        lastValue = filtered
        lastDerivative = derivative
        return filtered
    }

    mutating func reset() {
        lastTime = nil
        lastValue = nil
        lastDerivative = 0
    }
}

/// Applies a One Euro filter to each landmark coordinate. Filters reset after
/// detection gaps so stale state doesn't drag a reacquired landmark.
nonisolated struct LandmarkSmoother: Sendable {
    var minConfidence: Float
    var maxGap: Double
    private var minCutoff: Double
    private var beta: Double
    private var filters: [BodyJoint: (x: OneEuroFilter, y: OneEuroFilter)] = [:]

    init(minCutoff: Double = 2.0, beta: Double = 5.0, minConfidence: Float = 0.1, maxGap: Double = 0.5) {
        self.minCutoff = minCutoff
        self.beta = beta
        self.minConfidence = minConfidence
        self.maxGap = maxGap
    }

    mutating func smooth(_ frame: FrameLandmarks) -> FrameLandmarks {
        var out = frame
        for (joint, p) in frame.points {
            guard p.confidence >= minConfidence else {
                filters[joint] = nil
                continue
            }
            var pair = filters[joint] ?? (
                x: OneEuroFilter(minCutoff: minCutoff, beta: beta),
                y: OneEuroFilter(minCutoff: minCutoff, beta: beta)
            )
            if let last = pair.x.timeOfLastSample, frame.timestamp - last > maxGap {
                pair.x.reset()
                pair.y.reset()
            }
            let sx = pair.x.filter(Double(p.x), at: frame.timestamp)
            let sy = pair.y.filter(Double(p.y), at: frame.timestamp)
            filters[joint] = pair
            out.points[joint] = LandmarkPoint(x: Float(sx), y: Float(sy), confidence: p.confidence)
        }
        return out
    }

    mutating func reset() {
        filters.removeAll()
    }
}

/// Zero-lag smoothing for offline analysis (§5.2): a causal forward pass
/// followed by a backward pass, which cancels the phase lag the live filter
/// necessarily has.
nonisolated enum OfflineSmoother {
    /// Higher cutoffs than the live filter: the forward-backward pass already
    /// averages noise, and a lower cutoff measurably attenuates the ankle
    /// circle near BDC (velocity ≈ 0 ⇒ cutoff at minimum), biasing knee
    /// extension low.
    static func zeroLag(_ series: LandmarkSeries, minCutoff: Double = 4.0, beta: Double = 10.0) -> LandmarkSeries {
        guard series.frames.count > 2 else { return series }
        let forward = pass(series.frames, minCutoff: minCutoff, beta: beta)

        // Backward pass: mirror timestamps so the filter sees increasing time.
        let tMax = forward.last!.timestamp
        var reversed: [FrameLandmarks] = forward.reversed()
        for i in reversed.indices {
            reversed[i].timestamp = tMax - reversed[i].timestamp
        }
        var backward = pass(reversed, minCutoff: minCutoff, beta: beta)
        backward.reverse()
        for i in backward.indices {
            backward[i].timestamp = series.frames[i].timestamp
        }
        return LandmarkSeries(frames: backward)
    }

    private static func pass(_ frames: [FrameLandmarks], minCutoff: Double, beta: Double) -> [FrameLandmarks] {
        var smoother = LandmarkSmoother(minCutoff: minCutoff, beta: beta)
        return frames.map { smoother.smooth($0) }
    }
}
