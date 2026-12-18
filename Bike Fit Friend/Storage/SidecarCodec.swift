import Foundation

/// Binary sidecar file formats for per-frame landmark series and sensor
/// telemetry (§3.4 of plan.md). These sit next to the session video instead of
/// living in SwiftData rows (~51k floats per session).
///
/// Landmark file ("BFLM", version 1):
///   magic[4] | UInt16 version | UInt16 jointCount | UInt32 frameCount
///   frame: Float64 timestamp, then jointCount × (Float32 x, Float32 y, Float32 confidence)
///   Joints are written in `BodyJoint.storageOrder`; missing joints have confidence 0.
///
/// Telemetry file ("BFTL", version 1):
///   magic[4] | UInt16 version | UInt32 sampleCount
///   sample: Float64 time, UInt8 channel, Float32 value
nonisolated enum SidecarCodec {
    enum CodecError: Error {
        case badMagic
        case unsupportedVersion(UInt16)
        case truncated
        case badValue
    }

    private static let landmarkMagic: [UInt8] = Array("BFLM".utf8)
    private static let telemetryMagic: [UInt8] = Array("BFTL".utf8)

    // MARK: - Landmarks

    static func encode(_ series: LandmarkSeries) -> Data {
        let joints = BodyJoint.storageOrder
        var data = Data()
        data.reserveCapacity(12 + series.frames.count * (8 + joints.count * 12))
        data.append(contentsOf: landmarkMagic)
        data.appendLE(UInt16(1))
        data.appendLE(UInt16(joints.count))
        data.appendLE(UInt32(series.frames.count))
        for frame in series.frames {
            data.appendLE(frame.timestamp.bitPattern)
            for joint in joints {
                let p = frame.points[joint] ?? LandmarkPoint(x: 0, y: 0, confidence: 0)
                data.appendLE(p.x.bitPattern)
                data.appendLE(p.y.bitPattern)
                data.appendLE(p.confidence.bitPattern)
            }
        }
        return data
    }

    static func decodeLandmarks(_ data: Data) throws -> LandmarkSeries {
        var reader = Reader(data: data)
        guard try reader.readBytes(4) == landmarkMagic else { throw CodecError.badMagic }
        let version: UInt16 = try reader.readLE()
        guard version == 1 else { throw CodecError.unsupportedVersion(version) }
        let jointCount = Int(try reader.readLE() as UInt16)
        let frameCount = Int(try reader.readLE() as UInt32)
        let joints = BodyJoint.storageOrder
        guard jointCount == joints.count else { throw CodecError.badValue }

        var frames: [FrameLandmarks] = []
        frames.reserveCapacity(frameCount)
        for _ in 0..<frameCount {
            let timestamp = Double(bitPattern: try reader.readLE())
            var points: [BodyJoint: LandmarkPoint] = [:]
            points.reserveCapacity(jointCount)
            for joint in joints {
                let x = Float(bitPattern: try reader.readLE())
                let y = Float(bitPattern: try reader.readLE())
                let confidence = Float(bitPattern: try reader.readLE())
                if confidence > 0 {
                    points[joint] = LandmarkPoint(x: x, y: y, confidence: confidence)
                }
            }
            frames.append(FrameLandmarks(timestamp: timestamp, points: points))
        }
        return LandmarkSeries(frames: frames)
    }

    // MARK: - Telemetry

    static func encode(_ series: TelemetrySeries) -> Data {
        var data = Data()
        data.reserveCapacity(10 + series.samples.count * 13)
        data.append(contentsOf: telemetryMagic)
        data.appendLE(UInt16(1))
        data.appendLE(UInt32(series.samples.count))
        for s in series.samples {
            data.appendLE(s.time.bitPattern)
            data.append(s.channel.rawValue)
            data.appendLE(Float(s.value).bitPattern)
        }
        return data
    }

    static func decodeTelemetry(_ data: Data) throws -> TelemetrySeries {
        var reader = Reader(data: data)
        guard try reader.readBytes(4) == telemetryMagic else { throw CodecError.badMagic }
        let version: UInt16 = try reader.readLE()
        guard version == 1 else { throw CodecError.unsupportedVersion(version) }
        let count = Int(try reader.readLE() as UInt32)
        var samples: [TelemetrySample] = []
        samples.reserveCapacity(count)
        for _ in 0..<count {
            let time = Double(bitPattern: try reader.readLE())
            let channelRaw = try reader.readByte()
            let value = Float(bitPattern: try reader.readLE())
            guard let channel = TelemetryChannel(rawValue: channelRaw) else { throw CodecError.badValue }
            samples.append(TelemetrySample(time: time, channel: channel, value: Double(value)))
        }
        return TelemetrySeries(samples: samples)
    }

    // MARK: - Byte reader

    private struct Reader {
        let data: Data
        var offset: Int

        init(data: Data) {
            self.data = data
            self.offset = data.startIndex
        }

        mutating func readBytes(_ count: Int) throws -> [UInt8] {
            guard offset + count <= data.endIndex else { throw CodecError.truncated }
            let bytes = [UInt8](data[offset..<(offset + count)])
            offset += count
            return bytes
        }

        mutating func readByte() throws -> UInt8 {
            try readBytes(1)[0]
        }

        mutating func readLE<T: FixedWidthInteger>() throws -> T {
            let bytes = try readBytes(MemoryLayout<T>.size)
            var value: T = 0
            for (i, b) in bytes.enumerated() {
                value |= T(b) << (8 * i)
            }
            return value
        }
    }
}

nonisolated extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}
