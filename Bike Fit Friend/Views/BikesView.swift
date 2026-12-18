import SwiftData
import SwiftUI

/// Bike profile management: crank length drives the px→mm scale for side
/// sessions (§5.6); hip width is the optional front/rear reference dimension.
struct BikesView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \BikeProfile.createdAt) private var profiles: [BikeProfile]

    var body: some View {
        List {
            ForEach(profiles) { profile in
                NavigationLink {
                    BikeProfileEditView(profile: profile)
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(profile.name)
                            .font(.subheadline.weight(.semibold))
                        Text("\(String(format: "%.1f", profile.crankLengthMM)) mm cranks · \(profile.sessions.count) sessions")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .onDelete { offsets in
                for index in offsets {
                    modelContext.delete(profiles[index])
                }
                try? modelContext.save()
            }
        }
        .navigationTitle("Bikes")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    let profile = BikeProfile(name: "New bike")
                    modelContext.insert(profile)
                    try? modelContext.save()
                } label: {
                    Image(systemName: "plus")
                }
            }
        }
    }
}

struct BikeProfileEditView: View {
    @Bindable var profile: BikeProfile

    @State private var crankText = ""
    @State private var hipWidthText = ""

    var body: some View {
        Form {
            Section("Bike") {
                TextField("Name", text: $profile.name)
                LabeledContent("Crank length (mm)") {
                    TextField("172.5", text: $crankText)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                        .onChange(of: crankText) {
                            if let value = Double(crankText), value > 100, value < 220 {
                                profile.crankLengthMM = value
                            }
                        }
                }
            }

            Section {
                LabeledContent("Rider hip width (mm)") {
                    TextField("Optional", text: $hipWidthText)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                        .onChange(of: hipWidthText) {
                            if let value = Double(hipWidthText), value > 100, value < 600 {
                                profile.riderHipWidthMM = value
                            } else if hipWidthText.isEmpty {
                                profile.riderHipWidthMM = nil
                            }
                        }
                }
            } footer: {
                Text("Hip-joint to hip-joint distance. Used to scale front/rear measurements to millimeters; crank length handles the side view.")
            }

            Section("Notes") {
                TextField("Setup notes", text: $profile.notes, axis: .vertical)
                    .lineLimit(3...8)
            }

            Section("Paired sensors") {
                if profile.pairedSensorIDs.isEmpty {
                    Text("None — pair from the Record tab and save to this bike.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ForEach(profile.pairedSensorIDs, id: \.self) { id in
                    Text(id)
                        .font(.caption.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .onDelete { offsets in
                    profile.pairedSensorIDs.remove(atOffsets: offsets)
                }
            }
        }
        .navigationTitle(profile.name)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            crankText = String(format: "%.1f", profile.crankLengthMM)
            if let hip = profile.riderHipWidthMM {
                hipWidthText = String(format: "%.0f", hip)
            }
        }
    }
}
