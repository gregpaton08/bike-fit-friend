//
//  SessionAnalyzerTests.swift
//  Bike Fit FriendTests
//
//  End-to-end analysis against a synthetic side-view rider with known
//  kinematics: the ankle rides a circle of crank-length radius, the knee is
//  placed by two-link IK, so every reported angle has a computable ground
//  truth. This is the golden-file-style test rig from the plan's testing
//  strategy, with the fixture generated instead of recorded.
//

import Foundation
import Testing
@testable import Bike_Fit_Friend

/// Synthetic rider in a 1920×1080 side view, facing +x.
struct SyntheticRider {
    // Pixel-space geometry (Vision-style y-up).
    let videoWidth = 1920.0
    let videoHeight = 1080.0
    let bottomBracket = SIMD2<Double>(960, 300)
    let hip = SIMD2<Double>(880, 650)
    let shoulder: SIMD2<Double>
    let elbow: SIMD2<Double>
    let wrist: SIMD2<Double>
    let crankLengthMM = 172.5
    let scalePxPerMM = 1.2          // → crank radius 207 px
    let cadenceRPM = 90.0
    let femur: Double
    let shank: Double

    var crankRadiusPx: Double { crankLengthMM * scalePxPerMM }

    init() {
        // Torso at ~42°, arm bent ~155°.
        shoulder = hip + 380 * SIMD2(cos(42 * Double.pi / 180), sin(42 * Double.pi / 180))
        elbow = shoulder + SIMD2(150, -110)
        wrist = elbow + SIMD2(170, -75)
        // Equal femur/shank sized so the knee is comfortably bent at BDC.
        let ankleAtBDC = bottomBracket - SIMD2(0, crankLengthMM * 1.2)
        let reach = hip - ankleAtBDC
        let d = sqrt(reach.x * reach.x + reach.y * reach.y)
        let kneeAtBDC = 148.0 * Double.pi / 180
        let limb = sqrt(d * d / (2 * (1 - cos(kneeAtBDC))))
        femur = limb
        shank = limb
    }

    func anklePosition(at time: Double) -> SIMD2<Double> {
        // Phase 0 = TDC; y-up so +cos is the top of the circle.
        let phase = 2 * .pi * (cadenceRPM / 60.0) * time
        return bottomBracket + crankRadiusPx * SIMD2(sin(phase), cos(phase))
    }

    /// Two-link IK: knee position given hip and ankle, knee forward (+x).
    func kneePosition(ankle: SIMD2<Double>) -> SIMD2<Double> {
        let delta = ankle - hip
        let d = min(sqrt(delta.x * delta.x + delta.y * delta.y), femur + shank - 1e-6)
        let a = (femur * femur - shank * shank + d * d) / (2 * d)
        let h = sqrt(max(0, femur * femur - a * a))
        let mid = hip + a / d * delta
        let perp = SIMD2(-delta.y, delta.x) / d
        let candidate1 = mid + h * perp
        let candidate2 = mid - h * perp
        return candidate1.x >= candidate2.x ? candidate1 : candidate2
    }

    /// Ground-truth knee interior angle when the ankle is at `time`.
    func kneeAngle(at time: Double) -> Double {
        let ankle = anklePosition(at: time)
        let knee = kneePosition(ankle: ankle)
        return Geo.interiorAngle(at: knee, from: hip, to: ankle)
    }

    func series(seconds: Double = 12, noisePx: Double = 1.2, seed: UInt64 = 21) -> LandmarkSeries {
        var rng = SeededRandom(seed: seed)
        var frames: [FrameLandmarks] = []
        let frameCount = Int(seconds * 60)
        for i in 0..<frameCount {
            let t = Double(i) / 60.0
            let ankle = anklePosition(at: t)
            let knee = kneePosition(ankle: ankle)

            func landmark(_ p: SIMD2<Double>, confidence: Float = 0.9) -> LandmarkPoint {
                LandmarkPoint(
                    x: Float((p.x + rng.gaussian() * noisePx) / videoWidth),
                    y: Float((p.y + rng.gaussian() * noisePx) / videoHeight),
                    confidence: confidence
                )
            }

            var points: [BodyJoint: LandmarkPoint] = [
                .rightHip: landmark(hip),
                .rightKnee: landmark(knee),
                .rightAnkle: landmark(ankle),
                .rightShoulder: landmark(shoulder),
                .rightElbow: landmark(elbow),
                .rightWrist: landmark(wrist),
                .neck: landmark(shoulder + SIMD2(0, 30)),
                .root: landmark(hip + SIMD2(20, 10)),
            ]
            // Far-side leg: occluded, low confidence — must be gated out and
            // must not win near-side selection (§5.1).
            points[.leftHip] = LandmarkPoint(x: 0.4, y: 0.55, confidence: 0.15)
            points[.leftKnee] = LandmarkPoint(x: 0.45, y: 0.4, confidence: 0.12)
            points[.leftAnkle] = LandmarkPoint(x: 0.5, y: 0.3, confidence: 0.1)

            frames.append(FrameLandmarks(timestamp: t, points: points))
        }
        return LandmarkSeries(frames: frames)
    }

    var analysisInput: AnalysisInput {
        AnalysisInput(
            series: series(),
            viewMode: .side,
            crankLengthMM: crankLengthMM,
            riderHipWidthMM: nil,
            videoWidth: videoWidth,
            videoHeight: videoHeight,
            nearSideHint: nil
        )
    }
}

struct SessionAnalyzerTests {
    @Test func nearSideSelectionPicksConfidentLeg() {
        let rider = SyntheticRider()
        let result = SessionAnalyzer.analyze(rider.analysisInput)
        #expect(result.nearSide == .right)
        #expect(result.facing == 1)
    }

    @Test func cadenceWithinTolerance() {
        let rider = SyntheticRider()
        let result = SessionAnalyzer.analyze(rider.analysisInput)
        let cadence = try! #require(result.cadenceRPM)
        #expect(abs(cadence - rider.cadenceRPM) < 3)
        #expect(result.strokeCount >= 10)
    }

    @Test func kneeExtensionMatchesGroundTruth() {
        let rider = SyntheticRider()
        let result = SessionAnalyzer.analyze(rider.analysisInput)
        let metric = try! #require(result.metrics.first { $0.metric == .kneeExtensionBDC })
        // Ground truth at exact BDC (phase π → t = 1/3 s into each cycle).
        let truth = rider.kneeAngle(at: 1.0 / 3.0)
        #expect(abs(metric.mean - truth) < 3, "measured \(metric.mean), truth \(truth)")
        #expect(metric.perStroke.count == result.strokeCount)
    }

    @Test func scaleFactorFromAnkleCircle() {
        let rider = SyntheticRider()
        let result = SessionAnalyzer.analyze(rider.analysisInput)
        let scale = try! #require(result.scalePxPerMM)
        #expect(abs(scale - rider.scalePxPerMM) / rider.scalePxPerMM < 0.05,
                "scale \(scale) vs truth \(rider.scalePxPerMM)")
    }

    @Test func sideMetricSetComplete() {
        let rider = SyntheticRider()
        let result = SessionAnalyzer.analyze(rider.analysisInput)
        let ids = Set(result.metrics.map(\.metric))
        for expected in [MetricID.kneeExtensionBDC, .kneeFlexionTDC, .hipAngleTDC,
                         .torsoAngle, .elbowAngle, .kopsSetbackMM, .cadenceRPM] {
            #expect(ids.contains(expected), "missing \(expected)")
        }
        // Torso built at 42° — check it comes out close.
        let torso = try! #require(result.metrics.first { $0.metric == .torsoAngle })
        #expect(abs(torso.mean - 42) < 3)
    }

    @Test func eventsCoverAllKinds() {
        let rider = SyntheticRider()
        let result = SessionAnalyzer.analyze(rider.analysisInput)
        let kinds = Set(result.events.map(\.kind))
        #expect(kinds.contains(.bdc))
        #expect(kinds.contains(.tdc))
        #expect(kinds.contains(.threeOClock))
    }

    @Test func sensorCadenceOverridesVision() {
        let rider = SyntheticRider()
        var input = rider.analysisInput
        input.telemetry = TelemetrySeries(samples: (0..<12).map {
            TelemetrySample(time: Double($0), channel: .cadence, value: 87)
        })
        let result = SessionAnalyzer.analyze(input)
        #expect(result.cadenceRPM == 87)
    }

    @Test func telemetrySummaryComputed() {
        let rider = SyntheticRider()
        var input = rider.analysisInput
        input.telemetry = TelemetrySeries(samples: [
            TelemetrySample(time: 1, channel: .power, value: 200),
            TelemetrySample(time: 2, channel: .power, value: 220),
            TelemetrySample(time: 1, channel: .heartRate, value: 140),
        ])
        let result = SessionAnalyzer.analyze(input)
        #expect(result.avgPower == 210)
        #expect(result.maxPower == 220)
        #expect(result.avgHR == 140)
    }

    @Test func tooShortRecordingWarns() {
        let rider = SyntheticRider()
        var input = rider.analysisInput
        input.series = LandmarkSeries(frames: Array(input.series.frames.prefix(10)))
        let result = SessionAnalyzer.analyze(input)
        #expect(result.metrics.isEmpty)
        #expect(!result.warnings.isEmpty)
    }
}
