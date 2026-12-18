import Foundation
import Vision

nonisolated enum BodySide: String, Codable, Sendable, CaseIterable {
    case left
    case right

    var opposite: BodySide { self == .left ? .right : .left }
    var displayName: String { rawValue.capitalized }
}

/// The 19 body landmarks produced by `VNDetectHumanBodyPoseRequest`, in a stable
/// order used by the binary sidecar format (do not reorder cases — it is a file format).
nonisolated enum BodyJoint: String, CaseIterable, Codable, Sendable {
    case nose, leftEye, rightEye, leftEar, rightEar, neck
    case leftShoulder, rightShoulder, leftElbow, rightElbow, leftWrist, rightWrist
    case root, leftHip, rightHip, leftKnee, rightKnee, leftAnkle, rightAnkle

    static let storageOrder: [BodyJoint] = BodyJoint.allCases

    var visionName: VNHumanBodyPoseObservation.JointName {
        switch self {
        case .nose: return .nose
        case .leftEye: return .leftEye
        case .rightEye: return .rightEye
        case .leftEar: return .leftEar
        case .rightEar: return .rightEar
        case .neck: return .neck
        case .leftShoulder: return .leftShoulder
        case .rightShoulder: return .rightShoulder
        case .leftElbow: return .leftElbow
        case .rightElbow: return .rightElbow
        case .leftWrist: return .leftWrist
        case .rightWrist: return .rightWrist
        case .root: return .root
        case .leftHip: return .leftHip
        case .rightHip: return .rightHip
        case .leftKnee: return .leftKnee
        case .rightKnee: return .rightKnee
        case .leftAnkle: return .leftAnkle
        case .rightAnkle: return .rightAnkle
        }
    }

    init?(visionName: VNHumanBodyPoseObservation.JointName) {
        guard let match = BodyJoint.allCases.first(where: { $0.visionName == visionName }) else { return nil }
        self = match
    }

    static func shoulder(_ side: BodySide) -> BodyJoint { side == .left ? .leftShoulder : .rightShoulder }
    static func elbow(_ side: BodySide) -> BodyJoint { side == .left ? .leftElbow : .rightElbow }
    static func wrist(_ side: BodySide) -> BodyJoint { side == .left ? .leftWrist : .rightWrist }
    static func hip(_ side: BodySide) -> BodyJoint { side == .left ? .leftHip : .rightHip }
    static func knee(_ side: BodySide) -> BodyJoint { side == .left ? .leftKnee : .rightKnee }
    static func ankle(_ side: BodySide) -> BodyJoint { side == .left ? .leftAnkle : .rightAnkle }
}

nonisolated enum Skeleton {
    /// Bone connections for overlay drawing.
    static let bones: [(BodyJoint, BodyJoint)] = [
        (.nose, .neck),
        (.neck, .leftShoulder), (.neck, .rightShoulder),
        (.leftShoulder, .leftElbow), (.leftElbow, .leftWrist),
        (.rightShoulder, .rightElbow), (.rightElbow, .rightWrist),
        (.neck, .root),
        (.root, .leftHip), (.root, .rightHip),
        (.leftHip, .leftKnee), (.leftKnee, .leftAnkle),
        (.rightHip, .rightKnee), (.rightKnee, .rightAnkle),
    ]
}
