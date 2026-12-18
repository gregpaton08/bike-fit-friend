import SwiftData
import SwiftUI

/// Sessions tab: browse recorded sessions, open results, or pick two sessions
/// of the same view mode for before/after comparison (§6.3).
struct SessionsListView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \FitSession.date, order: .reverse) private var sessions: [FitSession]

    @State private var selecting = false
    @State private var selection: [FitSession] = []
    @State private var comparisonPair: ComparisonPair?

    struct ComparisonPair: Identifiable {
        let before: FitSession
        let after: FitSession
        var id: UUID { after.id }
    }

    var body: some View {
        List {
            if sessions.isEmpty {
                ContentUnavailableView(
                    "No sessions yet",
                    systemImage: "video.slash",
                    description: Text("Record a side-view session from the Record tab to get started.")
                )
            }
            ForEach(sessions) { session in
                if selecting {
                    Button {
                        toggleSelection(session)
                    } label: {
                        HStack {
                            Image(systemName: selection.contains(where: { $0.id == session.id })
                                  ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(.tint)
                            SessionRowView(session: session)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSelect(session))
                } else {
                    NavigationLink {
                        ResultsView(session: session)
                    } label: {
                        SessionRowView(session: session)
                    }
                }
            }
            .onDelete { offsets in
                guard !selecting else { return }
                for index in offsets {
                    SessionStore.delete(sessions[index], context: modelContext)
                }
            }
        }
        .navigationTitle("Sessions")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if sessions.count >= 2 {
                    Button(selecting ? "Cancel" : "Compare") {
                        selecting.toggle()
                        selection.removeAll()
                    }
                }
            }
            ToolbarItem(placement: .bottomBar) {
                if selecting {
                    Button {
                        startComparison()
                    } label: {
                        Text(selection.count == 2
                             ? "Compare selected"
                             : "Select two \(selection.first.map { $0.viewMode.title.lowercased() + " " } ?? "")sessions")
                            .font(.headline)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(selection.count != 2)
                }
            }
        }
        .navigationDestination(item: $comparisonPair) { pair in
            ComparisonView(before: pair.before, after: pair.after)
        }
    }

    /// Comparison only makes sense within a view mode (§6.3).
    private func canSelect(_ session: FitSession) -> Bool {
        guard let first = selection.first else { return true }
        return session.viewMode == first.viewMode
            && (selection.count < 2 || selection.contains { $0.id == session.id })
    }

    private func toggleSelection(_ session: FitSession) {
        if let index = selection.firstIndex(where: { $0.id == session.id }) {
            selection.remove(at: index)
        } else if selection.count < 2 {
            selection.append(session)
        }
    }

    private func startComparison() {
        guard selection.count == 2 else { return }
        // Chronological order: earlier session is "before".
        let sorted = selection.sorted { $0.date < $1.date }
        comparisonPair = ComparisonPair(before: sorted[0], after: sorted[1])
        selecting = false
        selection.removeAll()
    }
}

extension SessionsListView.ComparisonPair: Hashable {
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.before.id == rhs.before.id && lhs.after.id == rhs.after.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(before.id)
        hasher.combine(after.id)
    }
}

struct SessionRowView: View {
    let session: FitSession

    private var headline: String? {
        let id: MetricID? = switch session.viewMode {
        case .side: .kneeExtensionBDC
        case .front: .kneeLateralDeviationLeft
        case .rear: .pelvisTiltRange
        }
        guard let id, let metric = session.metric(id) else { return nil }
        return "\(metric.metric.displayName): \(metric.formattedValue)"
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: session.viewMode.iconName)
                .font(.title3)
                .foregroundStyle(.tint)
                .frame(width: 34)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(session.viewMode.title)
                        .font(.subheadline.weight(.semibold))
                    Text(session.date.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let headline {
                    Text(headline)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let note = session.adjustmentNote, !note.isEmpty {
                    Label(note, systemImage: "wrench.adjustable")
                        .font(.caption2)
                        .foregroundStyle(.blue)
                }
            }
            Spacer()
            if let bike = session.bikeProfile?.name {
                Text(bike)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
