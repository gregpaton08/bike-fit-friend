//
//  RecommendationEngineTests.swift
//  Bike Fit FriendTests
//

import Foundation
import Testing
@testable import Bike_Fit_Friend

struct RecommendationEngineTests {
    private func metric(_ id: MetricID, values: [Double], unit: String? = nil) -> MetricResult {
        MetricResult(metric: id, perStroke: values, unit: unit)
    }

    @Test func lowKneeExtensionSuggestsRaisingSaddle() {
        let recs = RecommendationEngine.recommendations(
            for: [metric(.kneeExtensionBDC, values: [134, 135, 133])],
            viewMode: .side
        )
        let saddle = try! #require(recs.first { $0.id == "saddle-low" })
        #expect(saddle.title.localizedCaseInsensitiveContains("too low"))
        // ~(145 − 134) × 2.5 ≈ 28mm estimate should appear in the detail.
        #expect(saddle.detail.contains("mm"))
    }

    @Test func highKneeExtensionSuggestsLoweringSaddle() {
        let recs = RecommendationEngine.recommendations(
            for: [metric(.kneeExtensionBDC, values: [155, 156])],
            viewMode: .side
        )
        #expect(recs.contains { $0.id == "saddle-high" })
    }

    @Test func inRangeKneeProducesNoSaddleRec() {
        let recs = RecommendationEngine.recommendations(
            for: [metric(.kneeExtensionBDC, values: [144, 146, 145])],
            viewMode: .side
        )
        #expect(!recs.contains { $0.id.hasPrefix("saddle") })
    }

    @Test func lockedElbowFlagsReach() {
        let recs = RecommendationEngine.recommendations(
            for: [metric(.elbowAngle, values: [176, 178])],
            viewMode: .side
        )
        #expect(recs.contains { $0.id == "reach-long" })
    }

    @Test func highVarianceFlagged() {
        let recs = RecommendationEngine.recommendations(
            for: [metric(.kneeExtensionBDC, values: [140, 150, 141, 149, 145])],
            viewMode: .side
        )
        #expect(recs.contains { $0.id.hasPrefix("variance-") })
    }

    @Test func hipRockingCrossChecksSideView() {
        let recs = RecommendationEngine.recommendations(
            for: [metric(.hipRockingLeft, values: [22, 24]), metric(.hipRockingRight, values: [20, 21])],
            viewMode: .rear
        )
        let rocking = try! #require(recs.first { $0.id == "hip-rocking" })
        #expect(rocking.detail.localizedCaseInsensitiveContains("side"))
    }

    @Test func unscaledPixelMetricsDontTriggerMMRules() {
        // Deviation reported in px (no scale factor): mm thresholds must not apply.
        let recs = RecommendationEngine.recommendations(
            for: [metric(.kneeLateralDeviationLeft, values: [80, 90], unit: "px")],
            viewMode: .front
        )
        #expect(!recs.contains { $0.id.hasPrefix("knee-track") })
    }

    @Test func asymmetryEscalatesToWarning() {
        let recs = RecommendationEngine.recommendations(
            for: [metric(.kneeLateralAsymmetry, values: [14])],
            viewMode: .front
        )
        let asym = try! #require(recs.first { $0.id == "knee-asym" })
        #expect(asym.severity == .warning)
        // Warnings sort first.
        #expect(recs.first?.id == "knee-asym")
    }
}

struct ComparisonEngineTests {
    @Test func deltaComputedForMatchingMetrics() {
        let before = [MetricResult(metric: .kneeExtensionBDC, perStroke: [135])]
        let after = [MetricResult(metric: .kneeExtensionBDC, perStroke: [144])]
        let deltas = ComparisonEngine.compare(before: before, after: after)
        let knee = try! #require(deltas.first { $0.metric == .kneeExtensionBDC })
        #expect(abs((knee.delta ?? 0) - 9) < 1e-9)
    }

    @Test func mismatchedUnitsProduceNoDelta() {
        let before = [MetricResult(metric: .kopsSetbackMM, perStroke: [40], unit: "px")]
        let after = [MetricResult(metric: .kopsSetbackMM, perStroke: [12], unit: "mm")]
        let deltas = ComparisonEngine.compare(before: before, after: after)
        #expect(deltas.first { $0.metric == .kopsSetbackMM }?.delta == nil)
    }

    @Test func effortMismatchThreshold() {
        #expect(ComparisonEngine.effortMismatch(powerA: 200, powerB: 260))
        #expect(!ComparisonEngine.effortMismatch(powerA: 200, powerB: 210))
        #expect(!ComparisonEngine.effortMismatch(powerA: nil, powerB: 210))
    }

    @Test func metricStatusAgainstTargets() {
        #expect(MetricResult(metric: .kneeExtensionBDC, perStroke: [145]).status == .inRange)
        #expect(MetricResult(metric: .kneeExtensionBDC, perStroke: [130]).status == .below)
        #expect(MetricResult(metric: .kneeExtensionBDC, perStroke: [155]).status == .above)
        #expect(MetricResult(metric: .kopsSetbackMM, perStroke: [10]).status == .reference)
        // px-denominated distance metrics never judge against mm targets.
        #expect(MetricResult(metric: .hipRockingLeft, perStroke: [50], unit: "px").status == .reference)
    }
}
