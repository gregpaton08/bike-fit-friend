import Foundation

nonisolated struct Recommendation: Identifiable, Sendable, Equatable {
    enum Severity: Int, Sendable, Comparable {
        case info = 0
        case suggestion = 1
        case warning = 2

        static func < (lhs: Severity, rhs: Severity) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    var id: String
    var severity: Severity
    var title: String
    var detail: String
    var measuredText: String
    var targetText: String
}

/// Maps measured metrics vs. target ranges to concrete adjustment suggestions
/// (§5.5). Degrees→mm uses the ~2.5 mm-per-degree heuristic from the plan;
/// everything is framed as guidance with the measured value and target
/// alongside — comfort and symptoms outrank textbook angles.
nonisolated enum RecommendationEngine {
    static let mmPerDegree = 2.5

    static func recommendations(for metrics: [MetricResult], viewMode: ViewMode) -> [Recommendation] {
        var recs: [Recommendation] = []
        let byID = Dictionary(uniqueKeysWithValues: metrics.map { ($0.metric, $0) })

        func measured(_ r: MetricResult) -> String { r.formattedValue }

        func add(_ id: String, _ severity: Recommendation.Severity, _ title: String, _ detail: String, _ r: MetricResult) {
            recs.append(Recommendation(id: id, severity: severity, title: title, detail: detail,
                                       measuredText: measured(r), targetText: r.metric.targetText))
        }

        switch viewMode {
        case .side:
            if let knee = byID[.kneeExtensionBDC], let target = knee.metric.target {
                let mid = (target.lowerBound + target.upperBound) / 2
                if knee.mean < target.lowerBound {
                    let mm = max(1, ((mid - knee.mean) * mmPerDegree).rounded())
                    add("saddle-low", .suggestion, "Saddle likely too low",
                        "Knee extension at bottom of stroke is below the target range. Estimated raise: ~\(Int(mm)) mm. Adjust in small steps and re-record.", knee)
                } else if knee.mean > target.upperBound {
                    let mm = max(1, ((knee.mean - mid) * mmPerDegree).rounded())
                    add("saddle-high", .suggestion, "Saddle likely too high",
                        "Knee extension at bottom of stroke is above the target range. Estimated drop: ~\(Int(mm)) mm. Overextension often shows up as hip rocking too — cross-check with a rear session.", knee)
                }
            }
            if let knee = byID[.kneeFlexionTDC], let target = knee.metric.target, knee.mean < target.lowerBound {
                add("tdc-closed", .info, "Very closed knee at top of stroke",
                    "The knee is tightly flexed at top dead center — typically saddle too low or cranks on the long side. If the saddle height checks out, consider crank length.", knee)
            }
            if let hip = byID[.hipAngleTDC], let target = hip.metric.target, hip.mean < target.lowerBound {
                add("hip-closed", .suggestion, "Hip angle very closed",
                    "A tightly closed hip at the top of the stroke can impinge breathing and power. Consider shortening reach or reducing drop (shorter/higher stem, spacers).", hip)
            }
            if let elbow = byID[.elbowAngle], let target = elbow.metric.target {
                if elbow.mean > 170 {
                    add("reach-long", .suggestion, "Arms locked — reach may be too long",
                        "Elbows near full extension usually mean the bars are too far away. Consider a shorter stem.", elbow)
                } else if elbow.mean < target.lowerBound {
                    add("reach-short", .info, "Deep elbow bend — reach may be too short",
                        "A very bent elbow can indicate cramped reach. If you also feel bunched up, consider a longer stem.", elbow)
                }
            }
            if let torso = byID[.torsoAngle] {
                if torso.mean > 50 {
                    add("torso-upright", .info, "Upright torso",
                        "More upright than typical endurance positions. Fine if comfortable — this is a note, not a fault.", torso)
                } else if torso.mean < 28 {
                    add("torso-aggressive", .info, "Aggressive torso angle",
                        "A very low torso demands hamstring/back flexibility. If you get lower-back or neck strain, raise the front end.", torso)
                }
            }
            if let kops = byID[.kopsSetbackMM], kops.unit == "mm", abs(kops.mean) > 20 {
                add("kops", .info, "Knee well \(kops.mean > 0 ? "ahead of" : "behind") pedal spindle",
                    "KOPS is a contested reference, not a rule — but a large offset is worth noting when adjusting saddle setback.", kops)
            }

        case .front:
            for id in [MetricID.kneeLateralDeviationLeft, .kneeLateralDeviationRight] {
                guard let dev = byID[id], let target = dev.metric.target, dev.unit == dev.metric.canonicalUnit,
                      dev.mean > target.upperBound else { continue }
                let side = id == .kneeLateralDeviationLeft ? "Left" : "Right"
                add("knee-track-\(side)", .suggestion, "\(side) knee tracking wide",
                    "Large lateral knee movement per stroke — commonly cleat position, stance width, or hip stability. An inward dive at the top of the stroke points at cleats/stance first.", dev)
            }
            if let asym = byID[.kneeLateralAsymmetry], let target = asym.metric.target,
               asym.unit == asym.metric.canonicalUnit, asym.mean > target.upperBound {
                add("knee-asym", .warning, "Left/right knee paths differ",
                    "Asymmetric knee tracking can reflect leg length discrepancy, cleat asymmetry, or injury compensation. Worth reviewing with a professional fitter if persistent.", asym)
            }

        case .rear:
            let rocking = [byID[.hipRockingLeft], byID[.hipRockingRight]].compactMap { $0 }
            if let worst = rocking.max(by: { $0.mean < $1.mean }), let target = worst.metric.target,
               worst.unit == worst.metric.canonicalUnit, worst.mean > target.upperBound {
                add("hip-rocking", .suggestion, "Hips rocking — saddle may be too high",
                    "Noticeable hip rocking usually means reaching for the pedals. Cross-check knee extension from a side-view session before lowering the saddle.", worst)
            }
            if let tilt = byID[.pelvisTiltRange], let target = tilt.metric.target, tilt.mean > target.upperBound {
                add("pelvis-tilt", .suggestion, "Pelvis tilting with each stroke",
                    "Rhythmic pelvis tilt synced to the stroke suggests overreach — the pelvis rolls to extend the leg. Check saddle height and reach.", tilt)
            }
            if let shoulder = byID[.shoulderTiltRange], let target = shoulder.metric.target, shoulder.mean > target.upperBound {
                add("shoulder-rock", .info, "Movement propagating to the shoulders",
                    "Shoulder-line oscillation follows pelvis instability — address the pelvis/saddle findings first.", shoulder)
            }
        }

        // Inter-stroke variance flags (§5.5): high spread means an unstable
        // position or noisy detection — either way, trust the number less.
        for metric in metrics {
            guard let threshold = metric.metric.varianceFlagThreshold, metric.perStroke.count >= 3 else { continue }
            let spread = metric.maxValue - metric.minValue
            if spread > threshold {
                recs.append(Recommendation(
                    id: "variance-\(metric.metric.rawValue)", severity: .info,
                    title: "\(metric.metric.displayName) varies stroke to stroke",
                    detail: "This measurement varied by \(String(format: "%.0f", spread)) \(metric.unit) across strokes — either the position is unstable or detection was noisy. Re-record with steady pedaling and good lighting to confirm.",
                    measuredText: metric.formattedValue, targetText: metric.metric.targetText))
            }
        }

        return recs.sorted { $0.severity > $1.severity }
    }
}
