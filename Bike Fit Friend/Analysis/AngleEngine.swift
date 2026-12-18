import Foundation

/// Every metric the app can report, with display metadata and target ranges
/// (§2 of plan.md). Ranges are mainstream fitting heuristics, presented as
/// guidance, not gospel.
nonisolated enum MetricID: String, Codable, Sendable, CaseIterable {
    // Side view
    case kneeExtensionBDC
    case kneeFlexionTDC
    case hipAngleTDC
    case torsoAngle
    case elbowAngle
    case kopsSetbackMM
    // Front view
    case kneeLateralDeviationLeft
    case kneeLateralDeviationRight
    case kneeLateralAsymmetry
    // Rear view
    case hipRockingLeft
    case hipRockingRight
    case pelvisTiltRange
    case shoulderTiltRange
    // Shared
    case cadenceRPM

    var displayName: String {
        switch self {
        case .kneeExtensionBDC: return "Knee extension at BDC"
        case .kneeFlexionTDC: return "Knee flexion at TDC"
        case .hipAngleTDC: return "Hip angle at TDC"
        case .torsoAngle: return "Torso angle"
        case .elbowAngle: return "Elbow angle"
        case .kopsSetbackMM: return "KOPS setback"
        case .kneeLateralDeviationLeft: return "Knee lateral deviation (L)"
        case .kneeLateralDeviationRight: return "Knee lateral deviation (R)"
        case .kneeLateralAsymmetry: return "Knee path L/R asymmetry"
        case .hipRockingLeft: return "Hip rocking (L)"
        case .hipRockingRight: return "Hip rocking (R)"
        case .pelvisTiltRange: return "Pelvis tilt oscillation"
        case .shoulderTiltRange: return "Shoulder line oscillation"
        case .cadenceRPM: return "Cadence"
        }
    }

    /// Unit the metric is defined in when a px→mm scale factor is available.
    var canonicalUnit: String {
        switch self {
        case .kneeExtensionBDC, .kneeFlexionTDC, .hipAngleTDC, .torsoAngle, .elbowAngle,
             .pelvisTiltRange, .shoulderTiltRange:
            return "°"
        case .kopsSetbackMM, .kneeLateralDeviationLeft, .kneeLateralDeviationRight,
             .kneeLateralAsymmetry, .hipRockingLeft, .hipRockingRight:
            return "mm"
        case .cadenceRPM:
            return "rpm"
        }
    }

    /// Target range, when one exists. `nil` means the metric is reported as a
    /// reference measurement without an in/out-of-range judgment.
    var target: ClosedRange<Double>? {
        switch self {
        case .kneeExtensionBDC: return 140...150
        case .kneeFlexionTDC: return 105...120
        case .hipAngleTDC: return 45...55
        case .torsoAngle: return 30...45
        case .elbowAngle: return 150...160
        case .kopsSetbackMM: return nil          // contested as a rule; reference only
        case .kneeLateralDeviationLeft, .kneeLateralDeviationRight: return 0...20
        case .kneeLateralAsymmetry: return 0...10
        case .hipRockingLeft, .hipRockingRight: return 0...15
        case .pelvisTiltRange, .shoulderTiltRange: return 0...4
        case .cadenceRPM: return nil
        }
    }

    var targetText: String {
        guard let target else { return "reference" }
        if target.lowerBound == 0 {
            return "≤ \(Self.format(target.upperBound)) \(canonicalUnit)"
        }
        return "\(Self.format(target.lowerBound))–\(Self.format(target.upperBound)) \(canonicalUnit)"
    }

    /// Inter-stroke range above which the measurement is flagged as unstable.
    var varianceFlagThreshold: Double? {
        switch self {
        case .kneeExtensionBDC, .kneeFlexionTDC: return 8
        case .hipAngleTDC, .torsoAngle, .elbowAngle: return 10
        default: return nil
        }
    }

    static func format(_ v: Double) -> String {
        v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v)
    }
}

nonisolated enum MetricStatus: String, Codable, Sendable {
    case inRange
    case below
    case above
    case reference
}

/// Aggregated result for one metric over a session (mean ± range across
/// strokes, §5.5).
nonisolated struct MetricResult: Codable, Sendable, Identifiable, Equatable {
    var metric: MetricID
    var mean: Double
    var minValue: Double
    var maxValue: Double
    var perStroke: [Double]
    var unit: String

    var id: String { metric.rawValue }

    var status: MetricStatus {
        guard let target = metric.target, unit == metric.canonicalUnit else { return .reference }
        if mean < target.lowerBound { return .below }
        if mean > target.upperBound { return .above }
        return .inRange
    }

    var formattedValue: String {
        let range = maxValue - minValue
        if perStroke.count > 1, range > 0.05 {
            return "\(MetricID.format(mean)) ± \(String(format: "%.1f", range / 2)) \(unit)"
        }
        return "\(MetricID.format(mean)) \(unit)"
    }

    init(metric: MetricID, perStroke: [Double], unit: String? = nil) {
        self.metric = metric
        self.perStroke = perStroke
        self.unit = unit ?? metric.canonicalUnit
        self.mean = Geo.mean(perStroke)
        self.minValue = perStroke.min() ?? 0
        self.maxValue = perStroke.max() ?? 0
    }
}

/// Per-frame joint angle computation (§5.3). All functions return nil when a
/// constituent landmark fails the confidence gate — a metric is only reported
/// for frames where every landmark it uses passes (§5.1).
nonisolated enum AngleEngine {
    /// Hip–knee–ankle interior angle at the knee. 180° = fully extended.
    static func kneeAngle(_ f: FrameLandmarks, side: BodySide, minConfidence: Float = FrameLandmarks.defaultMinConfidence) -> Double? {
        guard let hip = f.point(.hip(side), minConfidence: minConfidence),
              let knee = f.point(.knee(side), minConfidence: minConfidence),
              let ankle = f.point(.ankle(side), minConfidence: minConfidence) else { return nil }
        return Geo.interiorAngle(at: knee, from: hip, to: ankle)
    }

    /// Shoulder–hip–knee interior angle at the hip (closed hip angle).
    static func hipAngle(_ f: FrameLandmarks, side: BodySide, minConfidence: Float = FrameLandmarks.defaultMinConfidence) -> Double? {
        guard let shoulder = f.point(.shoulder(side), minConfidence: minConfidence),
              let hip = f.point(.hip(side), minConfidence: minConfidence),
              let knee = f.point(.knee(side), minConfidence: minConfidence) else { return nil }
        return Geo.interiorAngle(at: hip, from: shoulder, to: knee)
    }

    /// Shoulder–elbow–wrist interior angle. ~180° = locked arm.
    static func elbowAngle(_ f: FrameLandmarks, side: BodySide, minConfidence: Float = FrameLandmarks.defaultMinConfidence) -> Double? {
        guard let shoulder = f.point(.shoulder(side), minConfidence: minConfidence),
              let elbow = f.point(.elbow(side), minConfidence: minConfidence),
              let wrist = f.point(.wrist(side), minConfidence: minConfidence) else { return nil }
        return Geo.interiorAngle(at: elbow, from: shoulder, to: wrist)
    }

    /// Hip→shoulder line inclination vs. true horizontal, [0, 90].
    static func torsoAngle(_ f: FrameLandmarks, side: BodySide, minConfidence: Float = FrameLandmarks.defaultMinConfidence) -> Double? {
        guard let shoulder = f.point(.shoulder(side), minConfidence: minConfidence),
              let hip = f.point(.hip(side), minConfidence: minConfidence) else { return nil }
        return Geo.inclination(from: hip, to: shoulder)
    }

    /// Signed tilt of the left-hip→right-hip line vs. horizontal (rear view).
    static func pelvisTilt(_ f: FrameLandmarks, minConfidence: Float = FrameLandmarks.defaultMinConfidence) -> Double? {
        guard let l = f.point(.leftHip, minConfidence: minConfidence),
              let r = f.point(.rightHip, minConfidence: minConfidence) else { return nil }
        return Geo.lineTilt(from: l, to: r)
    }

    /// Signed tilt of the shoulder line vs. horizontal (rear view).
    static func shoulderTilt(_ f: FrameLandmarks, minConfidence: Float = FrameLandmarks.defaultMinConfidence) -> Double? {
        guard let l = f.point(.leftShoulder, minConfidence: minConfidence),
              let r = f.point(.rightShoulder, minConfidence: minConfidence) else { return nil }
        return Geo.lineTilt(from: l, to: r)
    }
}
