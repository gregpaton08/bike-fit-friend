import Foundation

nonisolated enum TelemetryChannel: UInt8, Codable, Sendable, CaseIterable {
    case power = 0
    case cadence = 1
    case heartRate = 2

    var displayName: String {
        switch self {
        case .power: return "Power"
        case .cadence: return "Cadence"
        case .heartRate: return "Heart Rate"
        }
    }

    var unit: String {
        switch self {
        case .power: return "W"
        case .cadence: return "rpm"
        case .heartRate: return "bpm"
        }
    }
}

nonisolated struct TelemetrySample: Sendable, Codable, Equatable {
    /// Seconds; recorded samples are relative to the start of the video.
    var time: Double
    var channel: TelemetryChannel
    var value: Double
}

nonisolated struct TelemetrySeries: Sendable {
    var samples: [TelemetrySample] = []

    var isEmpty: Bool { samples.isEmpty }

    func samples(for channel: TelemetryChannel) -> [TelemetrySample] {
        samples.filter { $0.channel == channel }
    }

    /// Last-known value for a channel at time `t` (hold-last semantics for
    /// overlaying ~1Hz sensor data on 60fps video). Returns nil if the most
    /// recent sample is older than `staleness` seconds.
    func value(_ channel: TelemetryChannel, at t: Double, staleness: Double = 5.0) -> Double? {
        var best: TelemetrySample?
        for s in samples where s.channel == channel && s.time <= t {
            if best == nil || s.time > best!.time { best = s }
        }
        guard let best, t - best.time <= staleness else { return nil }
        return best.value
    }

    func average(_ channel: TelemetryChannel) -> Double? {
        let values = samples(for: channel).map(\.value)
        guard !values.isEmpty else { return nil }
        return values.reduce(0, +) / Double(values.count)
    }

    func maximum(_ channel: TelemetryChannel) -> Double? {
        samples(for: channel).map(\.value).max()
    }
}
