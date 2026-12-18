import Foundation
import SwiftData

/// Persists finished recordings: moves the video into the session folder,
/// writes the landmark/telemetry sidecars, and inserts the SwiftData record.
@MainActor
enum SessionStore {
    enum StoreError: LocalizedError {
        case fileSystem(String)

        var errorDescription: String? {
            switch self {
            case .fileSystem(let message): return message
            }
        }
    }

    @discardableResult
    static func persist(artifacts: RecordingArtifacts,
                        analysis: AnalysisResult,
                        telemetry: TelemetrySeries,
                        viewMode: ViewMode,
                        profile: BikeProfile?,
                        crankLengthMM: Double,
                        discomfort: Set<DiscomfortTag>,
                        context: ModelContext) throws -> FitSession {
        let session = FitSession(
            viewMode: viewMode,
            duration: artifacts.duration,
            strokeCount: analysis.strokeCount,
            cadenceRPM: analysis.cadenceRPM,
            videoWidth: Double(artifacts.width),
            videoHeight: Double(artifacts.height),
            scalePxPerMM: analysis.scalePxPerMM,
            crankLengthMM: crankLengthMM,
            nearSide: analysis.nearSide,
            facing: analysis.facing,
            metrics: analysis.metrics,
            events: analysis.events,
            analysisWarnings: analysis.warnings,
            hasTelemetry: !telemetry.isEmpty
        )
        session.discomfortTags = Array(discomfort)
        session.avgPower = analysis.avgPower
        session.maxPower = analysis.maxPower
        session.avgHR = analysis.avgHR
        session.maxHR = analysis.maxHR
        session.bikeProfile = profile

        let fm = FileManager.default
        let folder = session.folderURL
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            if fm.fileExists(atPath: session.videoURL.path) {
                try fm.removeItem(at: session.videoURL)
            }
            try fm.moveItem(at: artifacts.videoURL, to: session.videoURL)
            try SidecarCodec.encode(artifacts.series).write(to: session.landmarksURL)
            if !telemetry.isEmpty {
                try SidecarCodec.encode(telemetry).write(to: session.telemetryURL)
            }
        } catch {
            try? fm.removeItem(at: folder)
            throw StoreError.fileSystem("Could not save session files: \(error.localizedDescription)")
        }

        context.insert(session)
        try context.save()
        return session
    }

    static func delete(_ session: FitSession, context: ModelContext) {
        try? FileManager.default.removeItem(at: session.folderURL)
        context.delete(session)
        try? context.save()
    }

    /// Loads the landmark sidecar off the main thread.
    nonisolated static func loadLandmarks(from url: URL) async throws -> LandmarkSeries {
        let data = try Data(contentsOf: url)
        return try SidecarCodec.decodeLandmarks(data)
    }

    nonisolated static func loadTelemetry(from url: URL) async -> TelemetrySeries? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? SidecarCodec.decodeTelemetry(data)
    }
}
