//
//  StrokeAnalysisTests.swift
//  Bike Fit FriendTests
//
//  Stroke segmentation and live stroke counting against synthetic pedaling
//  signals with known ground truth (~90rpm).
//

import Foundation
import Testing
@testable import Bike_Fit_Friend

struct StrokeAnalyzerTests {
    /// 12 seconds of 90rpm pedaling at 60fps with drift and jitter.
    private func syntheticAnkle(cadenceRPM: Double = 90, seconds: Double = 12,
                                noise: Double = 0.002) -> (t: [Double], y: [Double], x: [Double]) {
        var rng = SeededRandom(seed: 42)
        let f = cadenceRPM / 60.0
        var t: [Double] = []
        var y: [Double] = []
        var x: [Double] = []
        let frames = Int(seconds * 60)
        for i in 0..<frames {
            let time = Double(i) / 60.0
            let phase = 2 * .pi * f * time
            // Vision-normalized: y up. cos(phase): phase 0 = TDC (top).
            y.append(0.35 + 0.12 * cos(phase) + 0.005 * time + rng.gaussian() * noise)
            x.append(0.5 + 0.12 * sin(phase) + rng.gaussian() * noise)
            t.append(time)
        }
        return (t, y, x)
    }

    @Test func cadenceRecovered() {
        let (t, y, x) = syntheticAnkle()
        let analysis = StrokeAnalyzer.analyze(t: t, ankleY: y, ankleX: x)
        let cadence = try! #require(analysis.cadenceRPM)
        #expect(abs(cadence - 90) < 3)
    }

    @Test func strokeCountPlausible() {
        // 12s at 1.5Hz = 18 cycles → 17 complete BDC-to-BDC strokes; edges and
        // filtering can trim a couple.
        let (t, y, x) = syntheticAnkle()
        let analysis = StrokeAnalyzer.analyze(t: t, ankleY: y, ankleX: x)
        #expect(analysis.strokeCount >= 14)
        #expect(analysis.strokeCount <= 18)
    }

    @Test func bdcFramesAreAnkleMinima() {
        let (t, y, x) = syntheticAnkle(noise: 0.001)
        let analysis = StrokeAnalyzer.analyze(t: t, ankleY: y, ankleX: x)
        // Every BDC event should land within ~3 frames of a true minimum
        // (phase = π, i.e. t = (k + 0.5) / 1.5).
        for event in analysis.events where event.kind == .bdc {
            let phase = (event.time * 1.5).truncatingRemainder(dividingBy: 1)
            let distanceFromHalf = abs(phase - 0.5)
            #expect(distanceFromHalf < 0.1, "BDC at t=\(event.time), phase \(phase)")
        }
    }

    @Test func threeOClockIsForwardExtreme() {
        let (t, y, x) = syntheticAnkle(noise: 0.001)
        let analysis = StrokeAnalyzer.analyze(t: t, ankleY: y, ankleX: x, facing: 1)
        let events = analysis.events.filter { $0.kind == .threeOClock }
        #expect(!events.isEmpty)
        // Forward extreme of sin(phase) is at phase = π/2 → t = (k + 0.25)/1.5.
        for event in events {
            let phase = (event.time * 1.5).truncatingRemainder(dividingBy: 1)
            #expect(abs(phase - 0.25) < 0.1, "3-o'clock at t=\(event.time), phase \(phase)")
        }
    }

    @Test func noStrokesInStaticSignal() {
        var rng = SeededRandom(seed: 5)
        let t = (0..<600).map { Double($0) / 60.0 }
        let y = t.map { _ in 0.4 + rng.gaussian() * 0.002 }
        let analysis = StrokeAnalyzer.analyze(t: t, ankleY: y)
        #expect(analysis.cadenceRPM == nil)
        // Jitter alone must not fabricate a full stroke set.
        #expect(analysis.strokeCount < 3)
    }

    @Test func hysteresisExtremaAlternate() {
        let values = [0.0, 1.0, 0.0, -1.0, 0.0, 1.0, 0.0, -1.0, 0.0]
        let (maxima, minima) = StrokeAnalyzer.hysteresisExtrema(values, delta: 0.5)
        #expect(maxima == [1, 5])
        // Index 0 is a legitimate boundary minimum (the first rise past delta
        // commits it); period filtering downstream discards it if spurious.
        #expect(minima == [0, 3, 7])
    }
}

struct LiveStrokeCounterTests {
    @Test func countsStrokesAndDetectsPedaling() {
        var counter = LiveStrokeCounter()
        var rng = SeededRandom(seed: 9)
        // 10 seconds @ 90rpm = 15 cycles.
        for i in 0..<600 {
            let t = Double(i) / 60.0
            let y = 0.35 + 0.1 * cos(2 * .pi * 1.5 * t) + rng.gaussian() * 0.002
            counter.feed(y: y, t: t)
        }
        #expect(counter.pedaling)
        #expect(abs(counter.strokeCount - 15) <= 2)
        let cadence = try! #require(counter.cadenceRPM)
        #expect(abs(cadence - 90) < 6)
    }

    @Test func ignoresJitterWhileStationary() {
        var counter = LiveStrokeCounter()
        var rng = SeededRandom(seed: 13)
        for i in 0..<600 {
            counter.feed(y: 0.4 + rng.gaussian() * 0.002, t: Double(i) / 60.0)
        }
        #expect(!counter.pedaling)
        // Landmark jitter must never look like meaningful pedaling.
        #expect(counter.strokeCount <= 1)
    }

    @Test func resetClearsState() {
        var counter = LiveStrokeCounter()
        for i in 0..<600 {
            let t = Double(i) / 60.0
            counter.feed(y: 0.35 + 0.1 * cos(2 * .pi * 1.5 * t), t: t)
        }
        counter.reset()
        #expect(counter.strokeCount == 0)
        #expect(!counter.pedaling)
    }
}
