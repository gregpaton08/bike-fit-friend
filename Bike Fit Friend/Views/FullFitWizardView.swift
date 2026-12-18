import SwiftData
import SwiftUI

/// Full fit session wizard (§6.4): records all three views in sequence and
/// produces a combined report.
struct FullFitWizardView: View {
    @Environment(\.modelContext) private var modelContext
    let profile: BikeProfile?

    @State private var captured: [ViewMode: FitSession] = [:]
    @State private var report: FitReport?

    private var allDone: Bool {
        ViewMode.allCases.allSatisfy { captured[$0] != nil }
    }

    var body: some View {
        List {
            Section {
                Text("Record all three views in one sitting for a complete picture: saddle height from the side, knee tracking from the front, pelvic stability from the rear.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Steps") {
                ForEach(ViewMode.allCases) { mode in
                    if let session = captured[mode] {
                        NavigationLink {
                            ResultsView(session: session)
                        } label: {
                            Label {
                                HStack {
                                    Text("\(mode.title) view")
                                    Spacer()
                                    Text("\(session.strokeCount) strokes")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            } icon: {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(.green)
                            }
                        }
                    } else {
                        NavigationLink {
                            CaptureFlowView(profile: profile, mode: mode,
                                            targetStrokes: 15, countdownSeconds: 10,
                                            discomfort: [],
                                            onFinished: { captured[mode] = $0 },
                                            dismissOnFinish: true)
                        } label: {
                            Label("Record \(mode.title.lowercased()) view", systemImage: mode.iconName)
                        }
                    }
                }
            }

            if allDone {
                Section {
                    NavigationLink {
                        FullFitReportView(sessions: captured)
                    } label: {
                        Label("View combined report", systemImage: "doc.text.magnifyingglass")
                            .font(.headline)
                    }
                    .onAppear {
                        saveReportIfNeeded()
                    }
                }
            }
        }
        .navigationTitle("Full fit session")
    }

    private func saveReportIfNeeded() {
        guard report == nil else { return }
        let newReport = FitReport(
            sideSessionID: captured[.side]?.id,
            frontSessionID: captured[.front]?.id,
            rearSessionID: captured[.rear]?.id
        )
        modelContext.insert(newReport)
        try? modelContext.save()
        report = newReport
    }
}

/// Combined one-page report: headline metrics and all recommendations from
/// the three views in one place.
struct FullFitReportView: View {
    let sessions: [ViewMode: FitSession]

    var body: some View {
        List {
            ForEach(ViewMode.allCases) { mode in
                if let session = sessions[mode] {
                    Section("\(mode.title) view") {
                        ForEach(session.metrics) { metric in
                            MetricRowView(metric: metric)
                        }
                        let recs = RecommendationEngine.recommendations(for: session.metrics,
                                                                        viewMode: mode)
                        ForEach(recs) { rec in
                            RecommendationCardView(recommendation: rec)
                        }
                    }
                }
            }
            Section {
                Text("Work one change at a time, starting with saddle height — it affects everything downstream. Re-record after each change.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Fit report")
        .navigationBarTitleDisplayMode(.inline)
    }
}
