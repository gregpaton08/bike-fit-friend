import Foundation

/// Pure 2D angle math (§5.3). All angles in degrees. Coordinates follow the
/// Vision convention: origin bottom-left, y increases upward, so "horizontal"
/// is the true horizontal (the setup assistant enforces camera roll ≈ 0, which
/// is what makes horizontal-referenced angles valid).
nonisolated enum Geo {
    /// Interior joint angle at `vertex` formed by the segments vertex→a and
    /// vertex→c, in [0, 180]. Computed as atan2(|cross|, dot).
    static func interiorAngle(at vertex: SIMD2<Double>, from a: SIMD2<Double>, to c: SIMD2<Double>) -> Double {
        let v1 = a - vertex
        let v2 = c - vertex
        let cross = v1.x * v2.y - v1.y * v2.x
        let dot = v1.x * v2.x + v1.y * v2.y
        return atan2(abs(cross), dot) * 180 / .pi
    }

    /// Tilt of the (undirected) line p0→p1 relative to horizontal, in
    /// (-90, 90]. 0 means perfectly horizontal; sign follows atan2 with the
    /// direction folded into a half-turn. Used for pelvis/shoulder lines,
    /// where the oscillation of the signed value is the metric.
    static func lineTilt(from p0: SIMD2<Double>, to p1: SIMD2<Double>) -> Double {
        var a = atan2(p1.y - p0.y, p1.x - p0.x) * 180 / .pi
        if a > 90 { a -= 180 }
        if a <= -90 { a += 180 }
        return a
    }

    /// Magnitude of the line tilt, in [0, 90]. Used for the torso angle, which
    /// is reported as an unsigned inclination regardless of which way the
    /// rider faces.
    static func inclination(from p0: SIMD2<Double>, to p1: SIMD2<Double>) -> Double {
        abs(lineTilt(from: p0, to: p1))
    }

    // MARK: - Small statistics helpers shared by the analysis code

    static func mean(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        return values.reduce(0, +) / Double(values.count)
    }

    static func standardDeviation(_ values: [Double]) -> Double {
        guard values.count > 1 else { return 0 }
        let m = mean(values)
        let variance = values.reduce(0) { $0 + ($1 - m) * ($1 - m) } / Double(values.count - 1)
        return sqrt(variance)
    }

    static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        if sorted.count % 2 == 0 {
            return (sorted[mid - 1] + sorted[mid]) / 2
        }
        return sorted[mid]
    }

    /// Centered moving average with edge clamping. `window` is forced odd.
    static func movingAverage(_ values: [Double], window: Int) -> [Double] {
        guard values.count > 1, window > 1 else { return values }
        let w = window % 2 == 0 ? window + 1 : window
        let half = w / 2
        var out = [Double](repeating: 0, count: values.count)
        for i in values.indices {
            let lo = max(0, i - half)
            let hi = min(values.count - 1, i + half)
            var sum = 0.0
            for j in lo...hi { sum += values[j] }
            out[i] = sum / Double(hi - lo + 1)
        }
        return out
    }
}
