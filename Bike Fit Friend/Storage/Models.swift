import Foundation
import SwiftData

/// Pre-session discomfort check-in tags (§5.7). Fit changes should chase
/// symptoms and comfort, not just target angles.
nonisolated enum DiscomfortTag: String, CaseIterable, Codable, Sendable, Identifiable {
    case numbHands
    case kneePainAnterior
    case kneePainLateral
    case saddleDiscomfort
    case lowerBack
    case neckShoulder
    case footHotSpots

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .numbHands: return "Numb hands"
        case .kneePainAnterior: return "Knee pain (front)"
        case .kneePainLateral: return "Knee pain (side/back)"
        case .saddleDiscomfort: return "Saddle discomfort"
        case .lowerBack: return "Lower back pain"
        case .neckShoulder: return "Neck / shoulder pain"
        case .footHotSpots: return "Foot hot spots"
        }
    }
}

@Model
final class BikeProfile {
    var name: String
    var crankLengthMM: Double
    /// Optional reference dimension for front/rear px→mm scaling (§5.6).
    var riderHipWidthMM: Double?
    var notes: String
    /// CBPeripheral identifier strings of paired sensors, for auto-reconnect.
    var pairedSensorIDs: [String]
    var createdAt: Date

    @Relationship(deleteRule: .cascade, inverse: \FitSession.bikeProfile)
    var sessions: [FitSession] = []

    init(name: String, crankLengthMM: Double = 172.5, riderHipWidthMM: Double? = nil, notes: String = "") {
        self.name = name
        self.crankLengthMM = crankLengthMM
        self.riderHipWidthMM = riderHipWidthMM
        self.notes = notes
        self.pairedSensorIDs = []
        self.createdAt = .now
    }
}

@Model
final class FitSession {
    @Attribute(.unique) var id: UUID
    var date: Date
    var viewModeRaw: String
    var duration: Double
    var strokeCount: Int
    var cadenceRPM: Double?

    var videoWidth: Double
    var videoHeight: Double
    var scalePxPerMM: Double?
    var crankLengthMM: Double
    var nearSideRaw: String?
    var facing: Double

    var avgPower: Double?
    var maxPower: Double?
    var avgHR: Double?
    var maxHR: Double?
    var hasTelemetry: Bool

    var metrics: [MetricResult]
    var events: [StrokeEvent]
    var analysisWarnings: [String]

    /// "raised saddle 5mm" — the label for before/after comparison (§6.2).
    var adjustmentNote: String?
    var discomfortRaw: [String]
    var freeNote: String

    var bikeProfile: BikeProfile?

    init(id: UUID = UUID(), date: Date = .now, viewMode: ViewMode, duration: Double,
         strokeCount: Int, cadenceRPM: Double?, videoWidth: Double, videoHeight: Double,
         scalePxPerMM: Double?, crankLengthMM: Double, nearSide: BodySide?, facing: Double,
         metrics: [MetricResult], events: [StrokeEvent], analysisWarnings: [String],
         hasTelemetry: Bool) {
        self.id = id
        self.date = date
        self.viewModeRaw = viewMode.rawValue
        self.duration = duration
        self.strokeCount = strokeCount
        self.cadenceRPM = cadenceRPM
        self.videoWidth = videoWidth
        self.videoHeight = videoHeight
        self.scalePxPerMM = scalePxPerMM
        self.crankLengthMM = crankLengthMM
        self.nearSideRaw = nearSide?.rawValue
        self.facing = facing
        self.metrics = metrics
        self.events = events
        self.analysisWarnings = analysisWarnings
        self.hasTelemetry = hasTelemetry
        self.discomfortRaw = []
        self.freeNote = ""
    }

    var viewMode: ViewMode { ViewMode(rawValue: viewModeRaw) ?? .side }
    var nearSide: BodySide? { nearSideRaw.flatMap(BodySide.init(rawValue:)) }

    var discomfortTags: [DiscomfortTag] {
        get { discomfortRaw.compactMap(DiscomfortTag.init(rawValue:)) }
        set { discomfortRaw = newValue.map(\.rawValue) }
    }

    var videoAspect: Double {
        videoHeight > 0 ? videoWidth / videoHeight : 16.0 / 9.0
    }

    // Sidecar files live next to the video in Documents/Sessions/<id>/ (§3.4).
    var folderURL: URL { SessionFiles.folderURL(for: id) }
    var videoURL: URL { folderURL.appendingPathComponent("video.mov") }
    var landmarksURL: URL { folderURL.appendingPathComponent("landmarks.bin") }
    var telemetryURL: URL { folderURL.appendingPathComponent("telemetry.bin") }

    func metric(_ id: MetricID) -> MetricResult? {
        metrics.first { $0.metric == id }
    }
}

/// A combined three-view fit report (§6.4). Sessions are referenced by id so
/// deleting a report never touches the sessions.
@Model
final class FitReport {
    var date: Date
    var sideSessionID: UUID?
    var frontSessionID: UUID?
    var rearSessionID: UUID?

    init(date: Date = .now, sideSessionID: UUID? = nil, frontSessionID: UUID? = nil, rearSessionID: UUID? = nil) {
        self.date = date
        self.sideSessionID = sideSessionID
        self.frontSessionID = frontSessionID
        self.rearSessionID = rearSessionID
    }
}

/// File locations for session artifacts.
nonisolated enum SessionFiles {
    static var sessionsRoot: URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return documents.appendingPathComponent("Sessions", isDirectory: true)
    }

    static func folderURL(for id: UUID) -> URL {
        sessionsRoot.appendingPathComponent(id.uuidString, isDirectory: true)
    }
}
