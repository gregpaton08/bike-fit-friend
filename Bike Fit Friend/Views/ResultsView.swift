import Charts
import SwiftData
import SwiftUI

/// Per-session results screen (§6.2): metrics vs. targets, recommendation
/// cards, the frame scrubber, view-specific charts, notes, and export.
struct ResultsView: View {
    @Bindable var session: FitSession
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @State private var playback = PlaybackController()
    @State private var chartSeries: LandmarkSeries?
    @State private var exportedVideoURL: URL?
    @State private var exportedPDFURL: URL?
    @State private var exportingVideo = false
    @State private var exportProgress = 0.0
    @State private var exportError: String?
    @State private var confirmDelete = false

    private var recommendations: [Recommendation] {
        RecommendationEngine.recommendations(for: session.metrics, viewMode: session.viewMode)
    }

    var body: some View {
        List {
            headerSection
            if !session.analysisWarnings.isEmpty {
                warningsSection
            }
            measurementsSection
            recommendationsSection
            scrubberSection
            chartSection
            notesSection
            exportSection
        }
        .navigationTitle("\(session.viewMode.title) session")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await playback.load(videoURL: session.videoURL,
                                landmarksURL: session.landmarksURL,
                                telemetryURL: session.hasTelemetry ? session.telemetryURL : nil,
                                events: session.events)
            chartSeries = playback.series
        }
        .onDisappear {
            playback.teardown()
        }
        .confirmationDialog("Delete this session?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete session", role: .destructive) {
                SessionStore.delete(session, context: modelContext)
                dismiss()
            }
        }
        .toolbar {
            ToolbarItem(placement: .destructiveAction) {
                Button(role: .destructive) {
                    confirmDelete = true
                } label: {
                    Image(systemName: "trash")
                }
            }
        }
    }

    // MARK: - Sections

    private var headerSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text(session.date.formatted(date: .abbreviated, time: .shortened))
                    .font(.headline)
                HStack(spacing: 12) {
                    if let bike = session.bikeProfile?.name {
                        Label(bike, systemImage: "bicycle")
                    }
                    if let cadence = session.cadenceRPM {
                        Label(String(format: "%.0f rpm", cadence), systemImage: "arrow.triangle.2.circlepath")
                    }
                    Label("\(session.strokeCount) strokes", systemImage: "repeat")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                if session.avgPower != nil || session.avgHR != nil {
                    HStack(spacing: 12) {
                        if let power = session.avgPower {
                            Label(String(format: "avg %.0f W", power), systemImage: "bolt.fill")
                        }
                        if let hr = session.avgHR {
                            Label(String(format: "avg %.0f bpm", hr), systemImage: "heart.fill")
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                if session.scalePxPerMM == nil {
                    Text("No mm scale for this session — distance metrics are in pixels.")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }
        }
    }

    private var warningsSection: some View {
        Section {
            ForEach(session.analysisWarnings, id: \.self) { warning in
                Label(warning, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }

    private var measurementsSection: some View {
        Section("Measurements") {
            if session.metrics.isEmpty {
                Text("No metrics could be computed from this recording.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(session.metrics) { metric in
                MetricRowView(metric: metric)
            }
        }
    }

    @ViewBuilder
    private var recommendationsSection: some View {
        if !recommendations.isEmpty {
            Section {
                ForEach(recommendations) { rec in
                    RecommendationCardView(recommendation: rec)
                }
            } header: {
                Text("Recommendations")
            } footer: {
                Text("Guidance, not gospel — comfort and symptoms outrank textbook angles.")
            }
        }
    }

    private var scrubberSection: some View {
        Section("Verify frame by frame") {
            ScrubberView(session: session, playback: playback)
                .padding(.vertical, 4)
        }
    }

    @ViewBuilder
    private var chartSection: some View {
        if let series = chartSeries {
            switch session.viewMode {
            case .front:
                KneePathChartView(series: series, session: session)
            case .rear:
                RearOscillationChartView(series: series, session: session)
            case .side:
                EmptyView()
            }
        }
    }

    private var notesSection: some View {
        Section {
            TextField("Adjustment made (e.g. \"saddle +5 mm\")",
                      text: Binding(
                        get: { session.adjustmentNote ?? "" },
                        set: { session.adjustmentNote = $0.isEmpty ? nil : $0 }
                      ))
            if !session.discomfortTags.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Reported discomfort")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(session.discomfortTags.map(\.displayName).joined(separator: ", "))
                        .font(.caption)
                }
            }
        } header: {
            Text("Notes")
        } footer: {
            Text("The adjustment note becomes the label for before/after comparison.")
        }
    }

    private var exportSection: some View {
        Section("Export") {
            Button {
                exportAnnotatedVideo()
            } label: {
                if exportingVideo {
                    HStack {
                        ProgressView(value: exportProgress)
                        Text("\(Int(exportProgress * 100))%")
                            .font(.caption.monospacedDigit())
                    }
                } else {
                    Label("Annotated video", systemImage: "video.badge.waveform")
                }
            }
            .disabled(exportingVideo)
            if let url = exportedVideoURL {
                ShareLink("Share annotated video", item: url)
            }

            Button {
                exportedPDFURL = PDFExporter.exportSummary(
                    session: session,
                    recommendations: recommendations,
                    previous: nil
                )
            } label: {
                Label("One-page PDF summary", systemImage: "doc.richtext")
            }
            if let url = exportedPDFURL {
                ShareLink("Share PDF", item: url)
            }
            if let exportError {
                Text(exportError)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
    }

    private func exportAnnotatedVideo() {
        guard let series = playback.series else {
            exportError = "Landmark data not loaded yet."
            return
        }
        exportingVideo = true
        exportProgress = 0
        exportError = nil
        let input = ExportService.VideoInput(
            videoURL: session.videoURL,
            series: series,
            telemetry: playback.telemetry ?? TelemetrySeries(),
            viewMode: session.viewMode,
            displaySide: session.nearSide ?? .right,
            outputURL: FileManager.default.temporaryDirectory
                .appendingPathComponent("BikeFit-annotated-\(session.id.uuidString).mov")
        )
        Task {
            do {
                let url = try await ExportService.exportAnnotatedVideo(input) { progress in
                    Task { @MainActor in
                        exportProgress = progress
                    }
                }
                exportedVideoURL = url
            } catch {
                exportError = error.localizedDescription
            }
            exportingVideo = false
        }
    }
}

// MARK: - Front view chart (§6.2)

struct KneePathChartView: View {
    let series: LandmarkSeries
    let session: FitSession

    @State private var points: [ChartBuilder.KneePathPoint] = []

    var body: some View {
        Section("Knee path envelope") {
            if points.isEmpty {
                Text("Computing knee paths…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Chart(points) { point in
                    LineMark(
                        x: .value("Deviation", point.deviation),
                        y: .value("Stroke height", point.height),
                        series: .value("Stroke", point.seriesKey)
                    )
                    .foregroundStyle(by: .value("Side", point.side.displayName))
                    .opacity(0.6)
                }
                .chartXAxisLabel(session.scalePxPerMM == nil ? "Lateral deviation (px)" : "Lateral deviation (mm)")
                .chartYAxisLabel("Stroke height")
                .frame(height: 260)
                .padding(.vertical, 4)
            }
        }
        .task {
            let input = series
            let width = session.videoWidth
            let height = session.videoHeight
            let scale = session.scalePxPerMM
            points = await Task.detached(priority: .userInitiated) {
                ChartBuilder.kneePaths(series: input, videoWidth: width, videoHeight: height, scalePxPerMM: scale)
            }.value
        }
    }
}

// MARK: - Rear view charts (§6.2)

struct RearOscillationChartView: View {
    let series: LandmarkSeries
    let session: FitSession

    @State private var hipPoints: [ChartBuilder.TracePoint] = []
    @State private var tiltPoints: [ChartBuilder.TracePoint] = []

    var body: some View {
        Section("Hip oscillation") {
            if hipPoints.isEmpty {
                Text("Computing traces…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Chart(hipPoints) { point in
                    LineMark(
                        x: .value("Time", point.time),
                        y: .value("Offset", point.value)
                    )
                    .foregroundStyle(by: .value("Hip", point.series))
                }
                .chartXAxisLabel("Time (s)")
                .chartYAxisLabel(session.scalePxPerMM == nil ? "Vertical offset (px)" : "Vertical offset (mm)")
                .frame(height: 180)
                .padding(.vertical, 4)

                Chart(tiltPoints) { point in
                    LineMark(
                        x: .value("Time", point.time),
                        y: .value("Tilt", point.value)
                    )
                    .foregroundStyle(.purple)
                }
                .chartXAxisLabel("Time (s)")
                .chartYAxisLabel("Pelvis tilt (°)")
                .frame(height: 140)
                .padding(.vertical, 4)
            }
        }
        .task {
            let input = series
            let width = session.videoWidth
            let height = session.videoHeight
            let scale = session.scalePxPerMM
            let (hips, tilt) = await Task.detached(priority: .userInitiated) {
                (ChartBuilder.hipOscillation(series: input, videoWidth: width, videoHeight: height, scalePxPerMM: scale),
                 ChartBuilder.pelvisTiltTrace(series: input, videoWidth: width, videoHeight: height))
            }.value
            hipPoints = hips
            tiltPoints = tilt
        }
    }
}
