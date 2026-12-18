import CoreBluetooth
import SwiftUI

/// BLE sensor pairing (§5.8): scan for standard cycling services, connect,
/// and optionally persist pairings to a bike profile for auto-reconnect.
struct SensorPairingView: View {
    @Environment(SensorService.self) private var sensors
    let profile: BikeProfile?

    var body: some View {
        List {
            if !sensors.bluetoothOn {
                Section {
                    Label("Bluetooth is off — enable it to find sensors.",
                          systemImage: "antenna.radiowaves.left.and.right.slash")
                        .foregroundStyle(.orange)
                }
            }

            Section("Live data") {
                HStack {
                    TelemetryStripView(power: sensors.liveValue(.power),
                                       cadence: sensors.liveValue(.cadence),
                                       heartRate: sensors.liveValue(.heartRate))
                    Spacer()
                    Text("\(sensors.connectedCount) connected")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                ForEach(sensors.discovered) { sensor in
                    let connected = sensors.connectedPeripherals[sensor.id] != nil
                    Button {
                        if connected {
                            sensors.disconnect(sensor.peripheral)
                        } else {
                            sensors.connect(sensor.peripheral)
                        }
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(sensor.name)
                                    .foregroundStyle(.primary)
                                Text(sensor.kindText)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if connected {
                                Label("Connected", systemImage: "checkmark.circle.fill")
                                    .font(.caption)
                                    .foregroundStyle(.green)
                            } else {
                                Text("Connect")
                                    .font(.caption)
                                    .foregroundStyle(.tint)
                            }
                        }
                    }
                }
                if sensors.isScanning && sensors.discovered.isEmpty {
                    HStack {
                        ProgressView()
                        Text("Scanning…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Nearby sensors")
            } footer: {
                Text("Sensor not showing up? It may be busy: some sensors allow only one BLE connection at a time, so disconnect it from TrainerRoad, Zwift, or your head unit first. Sensors are always optional — recording works without them.")
            }

            if let profile, sensors.connectedCount > 0 {
                Section {
                    Button {
                        let ids = sensors.connectedPeripherals.keys.map(\.uuidString)
                        for id in ids where !profile.pairedSensorIDs.contains(id) {
                            profile.pairedSensorIDs.append(id)
                        }
                    } label: {
                        Label("Save connected sensors to \(profile.name)", systemImage: "bookmark")
                    }
                } footer: {
                    Text("Saved sensors auto-reconnect when you start a session with this bike.")
                }
            }
        }
        .navigationTitle("Sensors")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            sensors.startScan()
        }
        .onDisappear {
            sensors.stopScan()
        }
        .onChange(of: sensors.bluetoothOn) {
            if sensors.bluetoothOn {
                sensors.startScan()
            }
        }
    }
}
