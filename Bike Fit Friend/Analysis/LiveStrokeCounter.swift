import Foundation

/// Streaming BDC detector for the guided recording flow (§6.1): detects when
/// pedaling starts (ankle-Y becomes periodic) and counts completed strokes so
/// recording can auto-stop after N strokes. Same hysteresis idea as
/// `StrokeAnalyzer`, but causal, with an adaptive amplitude estimate.
nonisolated struct LiveStrokeCounter: Sendable {
    private(set) var strokeCount = 0
    private(set) var pedaling = false
    private(set) var cadenceRPM: Double?

    private var mode = 0 // 0 unknown, 1 seeking max, -1 seeking min
    private var candMax: (t: Double, y: Double)?
    private var candMin: (t: Double, y: Double)?
    private var lastCommittedMax: Double?
    private var rollingAmplitude: Double = 0
    private var recentBDCTimes: [Double] = []
    private var lastTime: Double?

    /// Minimum normalized-Y hysteresis (~2% of frame height) so noise on a
    /// stationary rider never counts strokes. Genuine pedaling swings the
    /// ankle ≥10% of frame height at typical framing.
    private let floorDelta = 0.02
    private let minInterval = 0.3
    private let maxInterval = 2.5

    /// Feed one sample of ankle vertical position in normalized coordinates.
    mutating func feed(y: Double, t: Double) {
        if let last = lastTime, t - last > 1.0 {
            softReset()
        }
        lastTime = t

        if candMax == nil || y > candMax!.y { candMax = (t, y) }
        if candMin == nil || y < candMin!.y { candMin = (t, y) }

        let delta = max(floorDelta, 0.25 * rollingAmplitude)

        switch mode {
        case 0:
            if let cm = candMax, y < cm.y - delta {
                commitMax(cm)
                candMin = (t, y)
            } else if let cm = candMin, y > cm.y + delta {
                commitMin(cm)
                candMax = (t, y)
            }
        case 1:
            if let cm = candMax, y < cm.y - delta {
                commitMax(cm)
                candMin = (t, y)
            }
        default:
            if let cm = candMin, y > cm.y + delta {
                commitMin(cm)
                candMax = (t, y)
            }
        }
    }

    private mutating func commitMax(_ extremum: (t: Double, y: Double)) {
        lastCommittedMax = extremum.y
        mode = -1
    }

    private mutating func commitMin(_ extremum: (t: Double, y: Double)) {
        mode = 1
        if let top = lastCommittedMax {
            let amplitude = top - extremum.y
            rollingAmplitude = rollingAmplitude == 0 ? amplitude : 0.7 * rollingAmplitude + 0.3 * amplitude
        }

        // A committed minimum is a BDC crossing.
        strokeCount += 1
        recentBDCTimes.append(extremum.t)
        if recentBDCTimes.count > 6 { recentBDCTimes.removeFirst() }
        updatePedalingState()
    }

    private mutating func updatePedalingState() {
        guard recentBDCTimes.count >= 3 else {
            pedaling = false
            cadenceRPM = nil
            return
        }
        var intervals: [Double] = []
        for i in 1..<recentBDCTimes.count {
            intervals.append(recentBDCTimes[i] - recentBDCTimes[i - 1])
        }
        let valid = intervals.suffix(3).filter { $0 >= minInterval && $0 <= maxInterval }
        pedaling = valid.count >= 2 && rollingAmplitude > 0.015
        if valid.count >= 2 {
            cadenceRPM = 60.0 / (valid.reduce(0, +) / Double(valid.count))
        } else {
            cadenceRPM = nil
        }
    }

    /// Keeps the amplitude estimate but clears periodicity state (used after
    /// signal gaps).
    private mutating func softReset() {
        mode = 0
        candMax = nil
        candMin = nil
        lastCommittedMax = nil
        recentBDCTimes.removeAll()
        pedaling = false
        cadenceRPM = nil
    }

    mutating func reset() {
        softReset()
        strokeCount = 0
        rollingAmplitude = 0
        lastTime = nil
    }
}
