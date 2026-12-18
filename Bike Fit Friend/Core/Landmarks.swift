import Foundation

/// One detected landmark in Vision's normalized image space:
/// x, y in [0, 1] with the origin at the bottom-left (y increases upward).
nonisolated struct LandmarkPoint: Sendable, Equatable {
    var x: Float
    var y: Float
    var confidence: Float

    var vector: SIMD2<Double> { SIMD2(Double(x), Double(y)) }
}

/// All landmarks detected on a single video frame.
nonisolated struct FrameLandmarks: Sendable {
    /// Seconds relative to the start of the recording (or host time for live frames).
    var timestamp: TimeInterval
    var points: [BodyJoint: LandmarkPoint]

    static let defaultMinConfidence: Float = 0.3

    func point(_ joint: BodyJoint, minConfidence: Float = FrameLandmarks.defaultMinConfidence) -> SIMD2<Double>? {
        guard let p = points[joint], p.confidence >= minConfidence else { return nil }
        return p.vector
    }

    func confidence(_ joint: BodyJoint) -> Float {
        points[joint]?.confidence ?? 0
    }

    /// Coordinates scaled per-axis. Used to map normalized landmarks into
    /// pixel space — angle and distance math must run on square pixels, since
    /// normalized coordinates are anisotropic (x/width vs. y/height).
    func scaled(x sx: Double, y sy: Double) -> FrameLandmarks {
        var out = self
        for (joint, p) in points {
            out.points[joint] = LandmarkPoint(
                x: Float(Double(p.x) * sx),
                y: Float(Double(p.y) * sy),
                confidence: p.confidence
            )
        }
        return out
    }
}

/// A recorded time series of per-frame landmarks.
nonisolated struct LandmarkSeries: Sendable {
    var frames: [FrameLandmarks] = []

    var count: Int { frames.count }
    var isEmpty: Bool { frames.isEmpty }
    var duration: Double {
        guard let first = frames.first, let last = frames.last else { return 0 }
        return last.timestamp - first.timestamp
    }

    var timestamps: [Double] { frames.map(\.timestamp) }

    func averageConfidence(of joint: BodyJoint) -> Double {
        guard !frames.isEmpty else { return 0 }
        let sum = frames.reduce(0.0) { $0 + Double($1.confidence(joint)) }
        return sum / Double(frames.count)
    }

    /// Continuous per-frame x/y series for one joint, gap-filled with the last
    /// valid value (leading gaps use the first valid value). `validFraction`
    /// reports how much of the series was actually detected.
    func filled(_ joint: BodyJoint, minConfidence: Float = FrameLandmarks.defaultMinConfidence)
        -> (t: [Double], x: [Double], y: [Double], validFraction: Double)
    {
        var t: [Double] = []
        var xs: [Double] = []
        var ys: [Double] = []
        t.reserveCapacity(frames.count)
        xs.reserveCapacity(frames.count)
        ys.reserveCapacity(frames.count)

        var last: SIMD2<Double>?
        var valid = 0
        var leadingGap = 0
        for frame in frames {
            t.append(frame.timestamp)
            if let p = frame.point(joint, minConfidence: minConfidence) {
                last = p
                valid += 1
            }
            if let p = last {
                xs.append(p.x)
                ys.append(p.y)
            } else {
                leadingGap += 1
                xs.append(.nan)
                ys.append(.nan)
            }
        }
        if leadingGap > 0, let firstX = xs.first(where: { !$0.isNaN }), let firstY = ys.first(where: { !$0.isNaN }) {
            for i in 0..<leadingGap {
                xs[i] = firstX
                ys[i] = firstY
            }
        }
        let fraction = frames.isEmpty ? 0 : Double(valid) / Double(frames.count)
        return (t, xs, ys, fraction)
    }

    /// Index of the frame nearest to `time` (binary search on timestamps).
    func index(at time: Double) -> Int? {
        guard !frames.isEmpty else { return nil }
        var lo = 0
        var hi = frames.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if frames[mid].timestamp < time { lo = mid + 1 } else { hi = mid }
        }
        if lo > 0, abs(frames[lo - 1].timestamp - time) < abs(frames[lo].timestamp - time) {
            return lo - 1
        }
        return lo
    }

    func frame(at time: Double) -> FrameLandmarks? {
        guard let i = index(at: time) else { return nil }
        return frames[i]
    }

    /// The whole series mapped from normalized to pixel coordinates.
    func pixelSpace(width: Double, height: Double) -> LandmarkSeries {
        LandmarkSeries(frames: frames.map { $0.scaled(x: width, y: height) })
    }
}
