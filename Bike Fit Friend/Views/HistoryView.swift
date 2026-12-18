import Charts
import SwiftData
import SwiftUI

/// The "fit log" (§6.3): metric trends across sessions annotated with
/// adjustment notes and discomfort tags — how adjustments get validated.
struct HistoryView: View {
    @Query(sort: \FitSession.date) private var sessions: [FitSession]

    @State private var mode: ViewMode = .side
    @State private var metricID: MetricID = .kneeExtensionBDC

    private var modeSessions: [FitSession] {
        sessions.filter { $0.viewMode == mode }
    }

    /// Metrics that actually occur in the selected mode's sessions.
    private var availableMetrics: [MetricID] {
        var seen = Set<MetricID>()
        for session in modeSessions {
            for metric in session.metrics {
                seen.insert(metric.metric)
            }
        }
        return MetricID.allCases.filter { seen.contains($0) }
    }

    private struct TrendPoint: Identifiable {
        let session: FitSession
        let value: Double
        var id: UUID { session.id }
    }

    private var trend: [TrendPoint] {
        modeSessions.compactMap { session in
            session.metric(metricID).map { TrendPoint(session: session, value: $0.mean) }
        }
    }

    var body: some View {
        List {
            Section {
                Picker("View", selection: $mode) {
                    ForEach(ViewMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                if availableMetrics.isEmpty {
                    ContentUnavailableView(
                        "No \(mode.title.lowercased()) sessions",
                        systemImage: "chart.xyaxis.line",
                        description: Text("Record sessions to build the fit log.")
                    )
                } else {
                    Picker("Metric", selection: $metricID) {
                        ForEach(availableMetrics, id: \.rawValue) { metric in
                            Text(metric.displayName).tag(metric)
                        }
                    }
                    trendChart
                }
            }

            if !modeSessions.isEmpty {
                Section("Fit log") {
                    ForEach(modeSessions.reversed()) { session in
                        fitLogRow(session)
                    }
                }
            }
        }
        .navigationTitle("History")
        .onChange(of: mode) {
            if !availableMetrics.contains(metricID), let first = availableMetrics.first {
                metricID = first
            }
        }
    }

    @ViewBuilder
    private var trendChart: some View {
        if trend.count < 2 {
            Text("Record at least two sessions with this metric to see a trend.")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            Chart {
                if let target = metricID.target, target.lowerBound > 0 {
                    RectangleMark(
                        yStart: .value("Target low", target.lowerBound),
                        yEnd: .value("Target high", target.upperBound)
                    )
                    .foregroundStyle(.green.opacity(0.12))
                }
                ForEach(trend) { point in
                    LineMark(
                        x: .value("Date", point.session.date),
                        y: .value(metricID.displayName, point.value)
                    )
                    PointMark(
                        x: .value("Date", point.session.date),
                        y: .value(metricID.displayName, point.value)
                    )
                    .annotation(position: .top, spacing: 4) {
                        if let note = point.session.adjustmentNote, !note.isEmpty {
                            Text(note)
                                .font(.system(size: 8))
                                .foregroundStyle(.blue)
                        }
                    }
                }
            }
            .chartYAxisLabel(metricID.canonicalUnit)
            .frame(height: 220)
            .padding(.vertical, 4)
        }
    }

    private func fitLogRow(_ session: FitSession) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(session.date.formatted(date: .abbreviated, time: .omitted))
                    .font(.caption.weight(.semibold))
                Spacer()
                if let metric = session.metric(metricID) {
                    Text(metric.formattedValue)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(metric.status.color)
                }
            }
            if let note = session.adjustmentNote, !note.isEmpty {
                Label(note, systemImage: "wrench.adjustable")
                    .font(.caption)
                    .foregroundStyle(.blue)
            }
            if !session.discomfortTags.isEmpty {
                Label(session.discomfortTags.map(\.displayName).joined(separator: ", "),
                      systemImage: "bandage")
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }
        }
        .padding(.vertical, 2)
    }
}
