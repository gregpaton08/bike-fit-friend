//
//  Bike_Fit_FriendTests.swift
//  Bike Fit FriendTests
//
//  Geometry, filtering, and codec tests for the analysis core.
//

import Foundation
import Testing
@testable import Bike_Fit_Friend

// MARK: - Geometry

struct GeometryTests {
    @Test func rightAngleAtVertex() {
        let angle = Geo.interiorAngle(at: SIMD2(0, 0), from: SIMD2(1, 0), to: SIMD2(0, 1))
        #expect(abs(angle - 90) < 1e-9)
    }

    @Test func straightLineIs180() {
        let angle = Geo.interiorAngle(at: SIMD2(0, 0), from: SIMD2(-1, 0), to: SIMD2(1, 0))
        #expect(abs(angle - 180) < 1e-9)
    }

    @Test func collapsedLimbIsZero() {
        let angle = Geo.interiorAngle(at: SIMD2(0, 0), from: SIMD2(1, 1), to: SIMD2(2, 2))
        #expect(abs(angle) < 1e-9)
    }

    @Test func lineTiltIsUndirected() {
        // Torso angle must not depend on which way the rider faces (§5.3).
        let facingRight = Geo.inclination(from: SIMD2(0, 0), to: SIMD2(1, 1))
        let facingLeft = Geo.inclination(from: SIMD2(0, 0), to: SIMD2(-1, 1))
        #expect(abs(facingRight - 45) < 1e-9)
        #expect(abs(facingLeft - 45) < 1e-9)
    }

    @Test func horizontalLineTiltIsZero() {
        #expect(abs(Geo.lineTilt(from: SIMD2(0, 0.5), to: SIMD2(1, 0.5))) < 1e-9)
    }

    @Test func movingAverageFlattensConstant() {
        let values = [Double](repeating: 3, count: 50)
        #expect(Geo.movingAverage(values, window: 7) == values)
    }
}

// MARK: - One Euro filter

struct OneEuroFilterTests {
    @Test func firstSamplePassesThrough() {
        var filter = OneEuroFilter()
        #expect(filter.filter(0.42, at: 0) == 0.42)
    }

    @Test func constantSignalIsUnchanged() {
        var filter = OneEuroFilter()
        var last = 0.0
        for i in 0..<100 {
            last = filter.filter(0.5, at: Double(i) / 60.0)
        }
        #expect(abs(last - 0.5) < 1e-9)
    }

    @Test func suppressesJitterWhilePassingPedalingMotion() {
        // §5.2's actual requirement: frame-to-frame jitter is suppressed
        // (stable readouts) while ~90rpm motion passes with its amplitude
        // intact. Roughness = mean |second difference|.
        var rng = SeededRandom(seed: 7)
        var filter = OneEuroFilter()
        var noisy: [Double] = []
        var filtered: [Double] = []
        for i in 0..<600 {
            let t = Double(i) / 60.0
            let clean = 0.4 + 0.1 * sin(2 * .pi * 1.5 * t)
            let sample = clean + rng.gaussian() * 0.004
            noisy.append(sample)
            filtered.append(filter.filter(sample, at: t))
        }
        func roughness(_ v: ArraySlice<Double>) -> Double {
            var sum = 0.0
            let values = Array(v)
            for i in 2..<values.count { sum += abs(values[i] - 2 * values[i - 1] + values[i - 2]) }
            return sum / Double(values.count - 2)
        }
        let window = 120...
        #expect(roughness(filtered[window]) < roughness(noisy[window]) * 0.6)
        let amplitudeIn = noisy[window].max()! - noisy[window].min()!
        let amplitudeOut = filtered[window].max()! - filtered[window].min()!
        #expect(amplitudeOut > amplitudeIn * 0.85)
    }

    @Test func zeroLagSmootherPreservesShape() {
        var frames: [FrameLandmarks] = []
        for i in 0..<300 {
            let t = Double(i) / 60.0
            let y = Float(0.4 + 0.1 * sin(2 * .pi * 1.5 * t))
            frames.append(FrameLandmarks(timestamp: t, points: [
                .rightAnkle: LandmarkPoint(x: 0.5, y: y, confidence: 0.9),
            ]))
        }
        let smoothed = OfflineSmoother.zeroLag(LandmarkSeries(frames: frames))
        #expect(smoothed.count == frames.count)
        #expect(smoothed.frames[150].timestamp == frames[150].timestamp)
        // Zero-lag: within a window containing exactly one true peak
        // (t = 1.5s at 1.5Hz), the smoothed peak must not be phase-shifted.
        let window = 70...110
        func peakTime(_ series: [FrameLandmarks]) -> Double {
            series[window].max { $0.points[.rightAnkle]!.y < $1.points[.rightAnkle]!.y }!.timestamp
        }
        #expect(abs(peakTime(frames) - peakTime(smoothed.frames)) < 0.05)
    }
}

// MARK: - Circle fit

struct CircleFitTests {
    @Test func recoversKnownCircle() {
        var rng = SeededRandom(seed: 3)
        var points: [SIMD2<Double>] = []
        for i in 0..<200 {
            let angle = Double(i) / 200.0 * 2 * .pi
            points.append(SIMD2(
                960 + 250 * cos(angle) + rng.gaussian() * 1.0,
                540 + 250 * sin(angle) + rng.gaussian() * 1.0
            ))
        }
        let fit = try! #require(CircleFit.fit(points))
        #expect(abs(fit.radius - 250) < 2.5)
        #expect(abs(fit.center.x - 960) < 2.5)
        #expect(abs(fit.center.y - 540) < 2.5)
        #expect(fit.rmsResidual < 3)
    }

    @Test func rejectsTooFewPoints() {
        #expect(CircleFit.fit([SIMD2(0, 0), SIMD2(1, 1)]) == nil)
    }
}

// MARK: - Sidecar codec

struct SidecarCodecTests {
    @Test func landmarkRoundTrip() throws {
        var rng = SeededRandom(seed: 11)
        var frames: [FrameLandmarks] = []
        for i in 0..<50 {
            var points: [BodyJoint: LandmarkPoint] = [:]
            for joint in BodyJoint.allCases where rng.uniform() > 0.2 {
                points[joint] = LandmarkPoint(
                    x: Float(rng.uniform()),
                    y: Float(rng.uniform()),
                    confidence: Float(0.1 + 0.9 * rng.uniform())
                )
            }
            frames.append(FrameLandmarks(timestamp: Double(i) / 60.0, points: points))
        }
        let original = LandmarkSeries(frames: frames)
        let decoded = try SidecarCodec.decodeLandmarks(SidecarCodec.encode(original))

        #expect(decoded.count == original.count)
        for (a, b) in zip(original.frames, decoded.frames) {
            #expect(a.timestamp == b.timestamp)
            #expect(a.points == b.points)
        }
    }

    @Test func telemetryRoundTrip() throws {
        let original = TelemetrySeries(samples: [
            TelemetrySample(time: 0.5, channel: .power, value: 213),
            TelemetrySample(time: 0.6, channel: .heartRate, value: 145),
            TelemetrySample(time: 1.5, channel: .cadence, value: 91),
        ])
        let decoded = try SidecarCodec.decodeTelemetry(SidecarCodec.encode(original))
        #expect(decoded.samples == original.samples)
    }

    @Test func rejectsGarbage() {
        #expect(throws: (any Error).self) {
            _ = try SidecarCodec.decodeLandmarks(Data([0, 1, 2, 3, 4, 5]))
        }
    }

    @Test func telemetryHoldLastSemantics() {
        let series = TelemetrySeries(samples: [
            TelemetrySample(time: 1.0, channel: .power, value: 200),
            TelemetrySample(time: 2.0, channel: .power, value: 220),
        ])
        #expect(series.value(.power, at: 1.5) == 200)
        #expect(series.value(.power, at: 2.5) == 220)
        #expect(series.value(.power, at: 0.5) == nil)      // nothing yet
        #expect(series.value(.power, at: 30) == nil)       // stale
        #expect(series.average(.power) == 210)
    }
}

// MARK: - Deterministic random helper shared by test files

struct SeededRandom {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed &* 6364136223846793005 &+ 1442695040888963407
    }

    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state
    }

    mutating func uniform() -> Double {
        Double(next() >> 11) / Double(1 << 53)
    }

    /// Box–Muller.
    mutating func gaussian() -> Double {
        let u1 = max(uniform(), 1e-12)
        let u2 = uniform()
        return sqrt(-2 * log(u1)) * cos(2 * .pi * u2)
    }
}
