import SwiftData
import SwiftUI

/// Record tab root: bike profile + view mode selection, discomfort check-in,
/// sensor status, then on to the camera setup screen (§6.1 steps 1–4).
struct RecordFlowView: View {
    @Environment(SensorService.self) private var sensors
    @Query(sort: \BikeProfile.createdAt) private var profiles: [BikeProfile]

    @State private var selectedProfileID: PersistentIdentifier?
    @State private var mode: ViewMode = .side
    @State private var targetStrokes = 15
    @State private var countdownSeconds = 10
    @State private var discomfort: Set<DiscomfortTag> = []

    private var selectedProfile: BikeProfile? {
        profiles.first { $0.persistentModelID == selectedProfileID } ?? profiles.first
    }

    var body: some View {
        Form {
            Section("Bike & view") {
                Picker("Bike", selection: $selectedProfileID) {
                    ForEach(profiles) { profile in
                        Text(profile.name).tag(Optional(profile.persistentModelID))
                    }
                }
                Picker("View", selection: $mode) {
                    ForEach(ViewMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                Text(mode.cameraPlacement)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Recording") {
                Stepper("Strokes to record: \(targetStrokes)", value: $targetStrokes, in: 5...40, step: 5)
                Stepper("Countdown: \(countdownSeconds)s", value: $countdownSeconds, in: 3...30)
                Text("Hold a steady ~90 rpm at moderate effort so sessions stay comparable.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                ForEach(DiscomfortTag.allCases) { tag in
                    Button {
                        if discomfort.contains(tag) {
                            discomfort.remove(tag)
                        } else {
                            discomfort.insert(tag)
                        }
                    } label: {
                        HStack {
                            Text(tag.displayName)
                                .foregroundStyle(.primary)
                            Spacer()
                            if discomfort.contains(tag) {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(.tint)
                            }
                        }
                    }
                }
            } header: {
                Text("Any discomfort right now?")
            } footer: {
                Text("Optional. Tracking symptoms alongside adjustments is how fit changes get validated.")
            }

            Section("Sensors (optional)") {
                HStack {
                    Image(systemName: sensors.connectedCount > 0
                          ? "antenna.radiowaves.left.and.right"
                          : "antenna.radiowaves.left.and.right.slash")
                        .foregroundStyle(sensors.connectedCount > 0 ? .green : .secondary)
                    Text(sensors.connectedCount > 0
                         ? "\(sensors.connectedCount) connected"
                         : "No sensors connected")
                    Spacer()
                    TelemetryStripView(power: sensors.liveValue(.power),
                                       cadence: sensors.liveValue(.cadence),
                                       heartRate: sensors.liveValue(.heartRate))
                }
                NavigationLink("Pair sensors") {
                    SensorPairingView(profile: selectedProfile)
                }
            }

            Section {
                NavigationLink {
                    CaptureFlowView(profile: selectedProfile, mode: mode,
                                    targetStrokes: targetStrokes,
                                    countdownSeconds: countdownSeconds,
                                    discomfort: discomfort)
                } label: {
                    Label("Continue to setup", systemImage: "camera.viewfinder")
                        .font(.headline)
                }
                NavigationLink {
                    FullFitWizardView(profile: selectedProfile)
                } label: {
                    Label("Full fit session (all three views)", systemImage: "list.clipboard")
                }
            }
        }
        .navigationTitle("Record")
        .onAppear {
            if selectedProfileID == nil {
                selectedProfileID = profiles.first?.persistentModelID
            }
        }
    }
}
