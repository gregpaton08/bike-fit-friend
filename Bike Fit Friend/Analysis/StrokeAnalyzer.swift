import Foundation

/// A crank-stroke event located in a recorded session.
nonisolated struct StrokeEvent: Codable, Sendable, Equatable {
    enum Kind: String, Codable, Sendable, CaseIterable {
        case bdc            // bottom dead center (ankle-Y minimum)
        case tdc            // top dead center (ankle-Y maximum)
        case threeOClock    // crank forward horizontal (ankle-X extremum toward facing direction)

        var displayName: String {
            switch self {
            case .bdc: return "BDC"
            case .tdc: return "TDC"
            case .threeOClock: return "3 o'clock"
            }
        }
    }

    var kind: Kind
    var time: Double
    var frameIndex: Int
}

/// One complete pedal stroke, delimited by consecutive BDC frames.
nonisolated struct Stroke: Sendable, Equatable {
    var startIndex: Int          // BDC frame index
    var endIndex: Int            // next BDC frame index
    var tdcIndex: Int?
    var threeOClockIndex: Int?
    var period: Double           // seconds
}

nonisolated struct StrokeAnalysis: Sendable {
    var strokes: [Stroke] = []
    var events: [StrokeEvent] = []
    var cadenceRPM: Double?

    var strokeCount: Int { strokes.count }
}

/// Stroke segmentation without a crank sensor (§5.4): the ankle's vertical
/// position is periodic with the pedal stroke. Detrend, smooth, then find
/// alternating extrema with hysteresis — minima are BDC, maxima are TDC.
nonisolated enum StrokeAnalyzer {
    static let minPeriod = 0.3     // 200 rpm
    static let maxPeriod = 3.0     // 20 rpm

    /// - Parameters:
    ///   - t: frame timestamps (seconds, monotonically increasing)
    ///   - ankleY: ankle vertical positions (any consistent unit; y-up)
    ///   - ankleX: optional ankle horizontal positions for 3-o'clock detection
    ///   - facing: +1 if the rider faces +x, -1 if -x (see SessionAnalyzer)
    static func analyze(t: [Double], ankleY: [Double], ankleX: [Double]? = nil, facing: Double = 1) -> StrokeAnalysis {
        guard t.count == ankleY.count, t.count >= 30 else { return StrokeAnalysis() }

        // Median frame interval, used to size the detrending window in frames.
        var dts: [Double] = []
        for i in 1..<t.count { dts.append(t[i] - t[i - 1]) }
        let dt = max(1e-4, Geo.median(dts))

        // Detrend (removes slow body drift) then lightly smooth.
        let trendWindow = max(5, Int((1.2 / dt).rounded()))
        let trend = Geo.movingAverage(ankleY, window: trendWindow)
        var detrended = [Double](repeating: 0, count: ankleY.count)
        for i in ankleY.indices { detrended[i] = ankleY[i] - trend[i] }
        let smoothed = Geo.movingAverage(detrended, window: 5)

        let delta = 0.5 * Geo.standardDeviation(smoothed)
        guard delta > 0 else { return StrokeAnalysis() }
        let (maxima, minima) = hysteresisExtrema(smoothed, delta: delta)
        guard minima.count >= 2 else { return StrokeAnalysis() }

        // Candidate strokes between consecutive BDCs, filtered to plausible
        // periods and to within 40% of the median period (drops spin-up and
        // detection glitches).
        var candidates: [Stroke] = []
        for i in 1..<minima.count {
            let start = minima[i - 1]
            let end = minima[i]
            let period = t[end] - t[start]
            guard period >= minPeriod, period <= maxPeriod else { continue }
            let tdc = maxima.first { $0 > start && $0 < end }
            candidates.append(Stroke(startIndex: start, endIndex: end, tdcIndex: tdc, threeOClockIndex: nil, period: period))
        }
        guard !candidates.isEmpty else { return StrokeAnalysis() }

        let medianPeriod = Geo.median(candidates.map(\.period))
        var strokes = candidates.filter { abs($0.period - medianPeriod) <= 0.4 * medianPeriod }

        // 3 o'clock: on the downstroke (TDC → end BDC) the crank passes forward
        // horizontal where the ankle is furthest in the facing direction.
        if let xs = ankleX, xs.count == t.count {
            for i in strokes.indices {
                guard let tdc = strokes[i].tdcIndex else { continue }
                var bestIdx: Int?
                var bestValue = -Double.infinity
                for j in tdc...strokes[i].endIndex {
                    let v = facing * xs[j]
                    if v > bestValue {
                        bestValue = v
                        bestIdx = j
                    }
                }
                strokes[i].threeOClockIndex = bestIdx
            }
        }

        // Cadence from the mean period (≥3 strokes required for stability).
        var cadence: Double?
        if strokes.count >= 3 {
            cadence = 60.0 / Geo.mean(strokes.map(\.period))
        }

        // Flatten to a sorted event list for the scrubber's jump buttons.
        var events: [StrokeEvent] = []
        var seenBDC = Set<Int>()
        for stroke in strokes {
            for idx in [stroke.startIndex, stroke.endIndex] where !seenBDC.contains(idx) {
                seenBDC.insert(idx)
                events.append(StrokeEvent(kind: .bdc, time: t[idx], frameIndex: idx))
            }
            if let tdc = stroke.tdcIndex {
                events.append(StrokeEvent(kind: .tdc, time: t[tdc], frameIndex: tdc))
            }
            if let o = stroke.threeOClockIndex {
                events.append(StrokeEvent(kind: .threeOClock, time: t[o], frameIndex: o))
            }
        }
        events.sort { $0.time < $1.time }

        return StrokeAnalysis(strokes: strokes, events: events, cadenceRPM: cadence)
    }

    /// Alternating extrema with hysteresis `delta`: an extremum is committed
    /// only once the signal has moved `delta` away from it, which makes the
    /// detector immune to jitter smaller than delta.
    static func hysteresisExtrema(_ values: [Double], delta: Double) -> (maxima: [Int], minima: [Int]) {
        guard values.count > 2, delta > 0 else { return ([], []) }
        var maxima: [Int] = []
        var minima: [Int] = []
        var candMax = 0
        var candMin = 0
        var mode = 0 // 0 unknown, 1 seeking max, -1 seeking min

        for i in 1..<values.count {
            let x = values[i]
            if x > values[candMax] { candMax = i }
            if x < values[candMin] { candMin = i }
            switch mode {
            case 0:
                if x < values[candMax] - delta {
                    maxima.append(candMax)
                    mode = -1
                    candMin = i
                } else if x > values[candMin] + delta {
                    minima.append(candMin)
                    mode = 1
                    candMax = i
                }
            case 1:
                if x < values[candMax] - delta {
                    maxima.append(candMax)
                    mode = -1
                    candMin = i
                }
            default:
                if x > values[candMin] + delta {
                    minima.append(candMin)
                    mode = 1
                    candMax = i
                }
            }
        }
        return (maxima, minima)
    }
}
