import Foundation

/// The three camera positions the app supports.
nonisolated enum ViewMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case side
    case front
    case rear

    var id: String { rawValue }

    var title: String {
        switch self {
        case .side: return "Side"
        case .front: return "Front"
        case .rear: return "Rear"
        }
    }

    var iconName: String {
        switch self {
        case .side: return "figure.outdoor.cycle"
        case .front: return "arrow.down.forward.and.arrow.up.backward"
        case .rear: return "arrow.uturn.backward"
        }
    }

    var cameraPlacement: String {
        switch self {
        case .side: return "Perpendicular to the bike, at hip height, 2–3 m away."
        case .front: return "Directly ahead of the bike, at handlebar height."
        case .rear: return "Directly behind the bike, at saddle height."
        }
    }

    /// Pre-recording checklist items (§4.3).
    var checklist: [String] {
        switch self {
        case .side:
            return [
                "Camera at hip height, 2–3 m away",
                "Both wheel axles on the guide line",
                "Rider fully in frame at top and bottom of stroke",
                "Good, even lighting on the rider",
                "Form-fitting clothing (loose fabric hides joints)",
            ]
        case .front:
            return [
                "Camera at handlebar height, directly ahead",
                "Head tube aligned on the centerline",
                "Handlebar ends level on the horizontal guide",
                "Both knees visible through the full stroke",
            ]
        case .rear:
            return [
                "Camera at saddle height, directly behind",
                "Seat tube and rear tire on the centerline",
                "Hips and shoulders fully in frame",
            ]
        }
    }

    var yawGuideInstruction: String {
        switch self {
        case .side:
            return "Pan the camera until both wheel axles sit on the horizontal line."
        case .front:
            return "Center the head tube on the vertical line; handlebar ends level."
        case .rear:
            return "Center the seat tube and rear tire on the vertical line."
        }
    }
}
