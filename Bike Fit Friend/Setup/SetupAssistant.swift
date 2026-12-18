import CoreMotion
import Foundation
import UIKit

/// CoreMotion-backed level for camera setup (§4.1). Camera misalignment is the
/// highest-likelihood source of skewed measurements, so this is load-bearing:
/// the recording flow gates on `isLevel`.
@MainActor
@Observable
final class SetupAssistant {
    private let manager = CMMotionManager()
    private let haptics = UINotificationFeedbackGenerator()

    /// Roll deviation from the nearest upright orientation (portrait or
    /// landscape), degrees. Rotates the reference horizontal used for torso
    /// angle if not ~0.
    private(set) var rollDeg: Double = 0
    /// Pitch of the camera axis vs. horizontal, degrees. Foreshortens vertical
    /// distances if not ~0.
    private(set) var pitchDeg: Double = 0
    private(set) var motionAvailable = true
    private(set) var running = false

    var toleranceDeg: Double = 1.0

    var rollInTolerance: Bool { abs(rollDeg) <= toleranceDeg }
    var pitchInTolerance: Bool { abs(pitchDeg) <= toleranceDeg }
    var isLevel: Bool { rollInTolerance && pitchInTolerance }

    private var wasLevel = false

    func start() {
        guard manager.isDeviceMotionAvailable else {
            motionAvailable = false
            return
        }
        guard !running else { return }
        running = true
        wasLevel = false
        haptics.prepare()
        manager.deviceMotionUpdateInterval = 1.0 / 30.0
        manager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
            guard let self, let gravity = motion?.gravity else { return }
            self.update(gravity: gravity)
        }
    }

    func stop() {
        manager.stopDeviceMotionUpdates()
        running = false
    }

    private func update(gravity g: CMAcceleration) {
        // Roll: angle of gravity in the screen plane, folded to the nearest
        // 90° multiple so the level works in portrait and landscape alike.
        let rollRaw = atan2(g.x, -g.y) * 180 / .pi
        let nearestUpright = (rollRaw / 90).rounded() * 90
        rollDeg = rollRaw - nearestUpright

        // Pitch: gravity component along the camera axis (device z). Zero when
        // the camera axis is horizontal.
        pitchDeg = atan2(-g.z, sqrt(g.x * g.x + g.y * g.y)) * 180 / .pi

        // Snap-to-green haptic on entering tolerance (§4.1).
        let level = isLevel
        if level && !wasLevel {
            haptics.notificationOccurred(.success)
        }
        wasLevel = level
    }
}
