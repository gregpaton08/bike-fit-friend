import CoreBluetooth
import Foundation
import QuartzCore

/// CoreBluetooth central for optional power / cadence / HR sensors (§5.8).
/// Standard GATT services only — Cycling Power (0x1818), Heart Rate (0x180D),
/// CSC (0x1816); no vendor SDKs. Sensors are fully optional: every recording
/// flow works with zero, one, or all connected.
///
/// Runs on the main queue — sample rates are ~1Hz, so there is nothing to gain
/// from a dedicated queue, and it keeps the observable state trivially safe.
@MainActor
@Observable
final class SensorService: NSObject {
    nonisolated static let powerServiceUUID = CBUUID(string: "1818")
    nonisolated static let heartRateServiceUUID = CBUUID(string: "180D")
    nonisolated static let cscServiceUUID = CBUUID(string: "1816")
    nonisolated static let powerMeasurementUUID = CBUUID(string: "2A63")
    nonisolated static let heartRateMeasurementUUID = CBUUID(string: "2A37")
    nonisolated static let cscMeasurementUUID = CBUUID(string: "2A5B")

    struct DiscoveredSensor: Identifiable {
        let peripheral: CBPeripheral
        var name: String
        var rssi: Int
        var services: [CBUUID]

        var id: UUID { peripheral.identifier }
        var kindText: String {
            var kinds: [String] = []
            if services.contains(SensorService.powerServiceUUID) { kinds.append("Power") }
            if services.contains(SensorService.heartRateServiceUUID) { kinds.append("Heart Rate") }
            if services.contains(SensorService.cscServiceUUID) { kinds.append("Cadence") }
            return kinds.isEmpty ? "Sensor" : kinds.joined(separator: " · ")
        }
    }

    private var central: CBCentralManager!
    private(set) var bluetoothOn = false
    private(set) var isScanning = false
    private(set) var discovered: [DiscoveredSensor] = []
    private(set) var connectedPeripherals: [UUID: CBPeripheral] = [:]

    // Live last-known values for the overlay data strip.
    private(set) var power: Double?
    private(set) var cadence: Double?
    private(set) var heartRate: Double?
    private(set) var lastSampleTime: [TelemetryChannel: Double] = [:]

    // Recording buffer; timestamps are host time, rebased on endCollecting.
    private var collecting = false
    private var buffer: [TelemetrySample] = []

    // Crank revolution state per peripheral for cadence derivation.
    private var crankState: [UUID: (revs: UInt16, time: UInt16)] = [:]

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: nil)
    }

    var connectedCount: Int { connectedPeripherals.count }

    func liveValue(_ channel: TelemetryChannel) -> Double? {
        // Hold-last with 5s staleness so a dropped sensor doesn't show frozen data.
        guard let t = lastSampleTime[channel], CACurrentMediaTime() - t < 5 else { return nil }
        switch channel {
        case .power: return power
        case .cadence: return cadence
        case .heartRate: return heartRate
        }
    }

    // MARK: - Scanning & connections

    func startScan() {
        guard bluetoothOn, !isScanning else { return }
        discovered.removeAll()
        isScanning = true
        central.scanForPeripherals(
            withServices: [Self.powerServiceUUID, Self.heartRateServiceUUID, Self.cscServiceUUID],
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]
        )
    }

    func stopScan() {
        guard isScanning else { return }
        central.stopScan()
        isScanning = false
    }

    func connect(_ peripheral: CBPeripheral) {
        peripheral.delegate = self
        central.connect(peripheral, options: nil)
    }

    func disconnect(_ peripheral: CBPeripheral) {
        central.cancelPeripheralConnection(peripheral)
    }

    /// Auto-reconnect sensors previously paired to the bike profile (§6.1).
    func autoReconnect(identifiers: [String]) {
        guard bluetoothOn else { return }
        let uuids = identifiers.compactMap(UUID.init(uuidString:))
        guard !uuids.isEmpty else { return }
        for peripheral in central.retrievePeripherals(withIdentifiers: uuids)
        where connectedPeripherals[peripheral.identifier] == nil {
            connect(peripheral)
        }
    }

    // MARK: - Recording

    func beginCollecting() {
        buffer.removeAll()
        collecting = true
    }

    /// Ends collection, rebasing sample times to be relative to the recording
    /// start. Capture PTS and `CACurrentMediaTime()` share the host clock, so
    /// this aligns telemetry with exact video frames.
    func endCollecting(rebasedTo startHostTime: Double) -> TelemetrySeries {
        collecting = false
        let samples = buffer
            .map { TelemetrySample(time: $0.time - startHostTime, channel: $0.channel, value: $0.value) }
            .filter { $0.time >= 0 }
        buffer.removeAll()
        return TelemetrySeries(samples: samples)
    }

    private func record(_ channel: TelemetryChannel, _ value: Double) {
        let now = CACurrentMediaTime()
        switch channel {
        case .power: power = value
        case .cadence: cadence = value
        case .heartRate: heartRate = value
        }
        lastSampleTime[channel] = now
        if collecting {
            buffer.append(TelemetrySample(time: now, channel: channel, value: value))
        }
    }

    // MARK: - GATT decoding

    private func decodePowerMeasurement(_ data: Data, from id: UUID) {
        guard data.count >= 4 else { return }
        let bytes = [UInt8](data)
        let flags = UInt16(bytes[0]) | (UInt16(bytes[1]) << 8)
        let instantaneousPower = Int16(bitPattern: UInt16(bytes[2]) | (UInt16(bytes[3]) << 8))
        record(.power, Double(instantaneousPower))

        // Optional fields precede crank data; walk the flag-dependent offsets.
        var offset = 4
        if flags & 0x0001 != 0 { offset += 1 }   // pedal power balance
        if flags & 0x0004 != 0 { offset += 2 }   // accumulated torque
        if flags & 0x0010 != 0 { offset += 6 }   // wheel revolution data
        if flags & 0x0020 != 0 {                  // crank revolution data
            guard data.count >= offset + 4 else { return }
            let revs = UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
            let time = UInt16(bytes[offset + 2]) | (UInt16(bytes[offset + 3]) << 8)
            updateCrankCadence(revs: revs, eventTime: time, from: id)
        }
    }

    private func decodeHeartRate(_ data: Data) {
        guard data.count >= 2 else { return }
        let bytes = [UInt8](data)
        let value: Double
        if bytes[0] & 0x01 != 0 {
            guard data.count >= 3 else { return }
            value = Double(UInt16(bytes[1]) | (UInt16(bytes[2]) << 8))
        } else {
            value = Double(bytes[1])
        }
        if value > 0 { record(.heartRate, value) }
    }

    private func decodeCSCMeasurement(_ data: Data, from id: UUID) {
        guard data.count >= 1 else { return }
        let bytes = [UInt8](data)
        let flags = bytes[0]
        var offset = 1
        if flags & 0x01 != 0 { offset += 6 }     // wheel revolution data
        if flags & 0x02 != 0 {                    // crank revolution data
            guard data.count >= offset + 4 else { return }
            let revs = UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
            let time = UInt16(bytes[offset + 2]) | (UInt16(bytes[offset + 3]) << 8)
            updateCrankCadence(revs: revs, eventTime: time, from: id)
        }
    }

    /// Cadence from cumulative crank revolutions + 1/1024s event time, with
    /// UInt16 rollover handling.
    private func updateCrankCadence(revs: UInt16, eventTime: UInt16, from id: UUID) {
        defer { crankState[id] = (revs, eventTime) }
        guard let previous = crankState[id] else { return }
        let dRevs = revs &- previous.revs
        let dTime = eventTime &- previous.time
        guard dTime > 0 else { return }
        if dRevs == 0 {
            record(.cadence, 0)
            return
        }
        let rpm = Double(dRevs) * 60.0 * 1024.0 / Double(dTime)
        guard rpm < 300 else { return }
        record(.cadence, rpm)
    }
}

// MARK: - CBCentralManagerDelegate (callbacks arrive on the main queue)

extension SensorService: @MainActor CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        bluetoothOn = central.state == .poweredOn
        if !bluetoothOn {
            isScanning = false
            connectedPeripherals.removeAll()
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let services = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? []
        let name = peripheral.name
            ?? (advertisementData[CBAdvertisementDataLocalNameKey] as? String)
            ?? "Unknown sensor"
        let sensor = DiscoveredSensor(peripheral: peripheral, name: name, rssi: RSSI.intValue, services: services)
        if let index = discovered.firstIndex(where: { $0.id == sensor.id }) {
            discovered[index] = sensor
        } else {
            discovered.append(sensor)
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        connectedPeripherals[peripheral.identifier] = peripheral
        peripheral.delegate = self
        peripheral.discoverServices([Self.powerServiceUUID, Self.heartRateServiceUUID, Self.cscServiceUUID])
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        connectedPeripherals.removeValue(forKey: peripheral.identifier)
        crankState.removeValue(forKey: peripheral.identifier)
        // Mid-session drop: try to get it back automatically.
        if error != nil {
            connect(peripheral)
        }
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        connectedPeripherals.removeValue(forKey: peripheral.identifier)
    }
}

// MARK: - CBPeripheralDelegate

extension SensorService: @MainActor CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        for service in peripheral.services ?? [] {
            switch service.uuid {
            case Self.powerServiceUUID:
                peripheral.discoverCharacteristics([Self.powerMeasurementUUID], for: service)
            case Self.heartRateServiceUUID:
                peripheral.discoverCharacteristics([Self.heartRateMeasurementUUID], for: service)
            case Self.cscServiceUUID:
                peripheral.discoverCharacteristics([Self.cscMeasurementUUID], for: service)
            default:
                break
            }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        for characteristic in service.characteristics ?? [] {
            switch characteristic.uuid {
            case Self.powerMeasurementUUID, Self.heartRateMeasurementUUID, Self.cscMeasurementUUID:
                peripheral.setNotifyValue(true, for: characteristic)
            default:
                break
            }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard error == nil, let data = characteristic.value else { return }
        switch characteristic.uuid {
        case Self.powerMeasurementUUID:
            decodePowerMeasurement(data, from: peripheral.identifier)
        case Self.heartRateMeasurementUUID:
            decodeHeartRate(data)
        case Self.cscMeasurementUUID:
            decodeCSCMeasurement(data, from: peripheral.identifier)
        default:
            break
        }
    }
}
