import Foundation

nonisolated struct MetricDelta: Identifiable, Sendable {
    var metric: MetricID
    var before: MetricResult?
    var after: MetricResult?

    var id: String { metric.rawValue }

    var delta: Double? {
        guard let before, let after, before.unit == after.unit else { return nil }
        return after.mean - before.mean
    }
}

/// Before/after session diffing (§6.3).
nonisolated enum ComparisonEngine {
    static func compare(before: [MetricResult], after: [MetricResult]) -> [MetricDelta] {
        let beforeByID = Dictionary(uniqueKeysWithValues: before.map { ($0.metric, $0) })
        let afterByID = Dictionary(uniqueKeysWithValues: after.map { ($0.metric, $0) })
        let ids = MetricID.allCases.filter { beforeByID[$0] != nil || afterByID[$0] != nil }
        return ids.map { MetricDelta(metric: $0, before: beforeByID[$0], after: afterByID[$0]) }
    }

    /// Angles aren't comparable across big effort differences (§5.8): warn
    /// when average power differs by more than 15%.
    static func effortMismatch(powerA: Double?, powerB: Double?) -> Bool {
        guard let a = powerA, let b = powerB, a > 0, b > 0 else { return false }
        return abs(a - b) / max(a, b) > 0.15
    }
}
