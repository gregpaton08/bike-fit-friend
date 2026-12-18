import CoreMedia
import Foundation
import Vision

/// Runs `VNDetectHumanBodyPoseRequest` on camera frames (§5.1). Called on the
/// capture queue — never the main thread.
nonisolated final class PoseEstimator: @unchecked Sendable {
    private let request = VNDetectHumanBodyPoseRequest()

    /// Landmarks below this are dropped entirely; the analysis layer applies
    /// its own stricter per-metric gate (0.3) on top.
    var floorConfidence: Float = 0.05

    /// Expects an upright buffer (the capture connection applies rotation).
    func estimate(_ sampleBuffer: CMSampleBuffer, timestamp: TimeInterval) -> FrameLandmarks? {
        let handler = VNImageRequestHandler(cmSampleBuffer: sampleBuffer, orientation: .up, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return nil
        }
        // Single rider assumed; take the most confident observation.
        guard let observation = request.results?.max(by: { $0.confidence < $1.confidence }),
              let recognized = try? observation.recognizedPoints(.all) else {
            return nil
        }

        var points: [BodyJoint: LandmarkPoint] = [:]
        points.reserveCapacity(recognized.count)
        for (name, point) in recognized {
            guard point.confidence >= floorConfidence,
                  let joint = BodyJoint(visionName: name) else { continue }
            points[joint] = LandmarkPoint(
                x: Float(point.location.x),
                y: Float(point.location.y),
                confidence: point.confidence
            )
        }
        guard !points.isEmpty else { return nil }
        return FrameLandmarks(timestamp: timestamp, points: points)
    }
}
