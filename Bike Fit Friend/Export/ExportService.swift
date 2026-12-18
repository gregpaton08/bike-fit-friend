import AVFoundation
import CoreGraphics
import CoreText
import Foundation
import UIKit

/// Session export (§6.5): annotated video with the skeleton, angle readouts,
/// and telemetry data strip burned in; and a one-page PDF summary shareable
/// with a professional fitter.
nonisolated enum ExportService {
    struct VideoInput: Sendable {
        var videoURL: URL
        var series: LandmarkSeries          // smoothed, display-ready
        var telemetry: TelemetrySeries
        var viewMode: ViewMode
        var displaySide: BodySide
        var outputURL: URL
    }

    enum ExportError: LocalizedError {
        case noVideoTrack
        case readerFailed
        case writerFailed

        var errorDescription: String? {
            switch self {
            case .noVideoTrack: return "The session video has no video track."
            case .readerFailed: return "Could not read the session video."
            case .writerFailed: return "Could not write the annotated video."
            }
        }
    }

    // MARK: - Annotated video

    /// Re-renders the recording with overlays via AVAssetReader → CoreGraphics
    /// → AVAssetWriter (§3.3: AVAssetReader, not AVAssetImageGenerator, for
    /// every-frame work).
    static func exportAnnotatedVideo(_ input: VideoInput,
                                     progress: @Sendable @escaping (Double) -> Void) async throws -> URL {
        let asset = AVURLAsset(url: input.videoURL)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw ExportError.noVideoTrack
        }
        let durationSeconds = try await asset.load(.duration).seconds
        let size = try await track.load(.naturalSize)
        let width = Int(size.width)
        let height = Int(size.height)

        let reader = try AVAssetReader(asset: asset)
        let readerOutput = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        guard reader.canAdd(readerOutput) else { throw ExportError.readerFailed }
        reader.add(readerOutput)

        try? FileManager.default.removeItem(at: input.outputURL)
        let writer = try AVAssetWriter(outputURL: input.outputURL, fileType: .mov)
        let writerInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ])
        writerInput.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: writerInput, sourcePixelBufferAttributes: nil)
        guard writer.canAdd(writerInput) else { throw ExportError.writerFailed }
        writer.add(writerInput)

        guard reader.startReading(), writer.startWriting() else {
            throw ExportError.writerFailed
        }
        writer.startSession(atSourceTime: .zero)

        var firstPTS: CMTime?
        while let sample = readerOutput.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let pixelBuffer = CMSampleBufferGetImageBuffer(sample) else { continue }
            let pts = CMSampleBufferGetPresentationTimeStamp(sample)
            if firstPTS == nil { firstPTS = pts }
            let relative = (pts - (firstPTS ?? pts)).seconds

            drawOverlay(on: pixelBuffer, at: relative, input: input, width: width, height: height)

            while !writerInput.isReadyForMoreMediaData {
                try await Task.sleep(for: .milliseconds(5))
            }
            adaptor.append(pixelBuffer, withPresentationTime: pts - (firstPTS ?? .zero))
            if durationSeconds > 0 {
                progress(min(1, relative / durationSeconds))
            }
        }

        writerInput.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw ExportError.writerFailed }
        return input.outputURL
    }

    /// Draws directly into the (already decoded) frame pixels. The CGContext
    /// origin is bottom-left, which matches Vision's normalized coordinates.
    private static func drawOverlay(on pixelBuffer: CVPixelBuffer, at time: Double,
                                    input: VideoInput, width: Int, height: Int) {
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer),
              let ctx = CGContext(
                data: base,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
              ) else { return }

        let w = CGFloat(width)
        let h = CGFloat(height)

        if let frame = input.series.frame(at: time) {
            func point(_ joint: BodyJoint) -> CGPoint? {
                guard let p = frame.point(joint) else { return nil }
                return CGPoint(x: p.x * w, y: p.y * h)
            }

            ctx.setStrokeColor(CGColor(red: 0.2, green: 1.0, blue: 0.5, alpha: 0.9))
            ctx.setLineWidth(max(2, w / 400))
            ctx.setLineCap(.round)
            for (a, b) in Skeleton.bones {
                guard let pa = point(a), let pb = point(b) else { continue }
                ctx.move(to: pa)
                ctx.addLine(to: pb)
            }
            ctx.strokePath()

            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.95))
            let r = max(3, w / 300)
            for joint in BodyJoint.allCases {
                guard let p = point(joint) else { continue }
                ctx.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
            }

            // Angle readouts (side view) in the top-left corner. Angles are
            // computed on pixel coordinates, not normalized ones.
            if input.viewMode == .side {
                let pixelFrame = frame.scaled(x: Double(width), y: Double(height))
                var lines: [String] = []
                if let knee = AngleEngine.kneeAngle(pixelFrame, side: input.displaySide) {
                    lines.append(String(format: "Knee %.0f°", knee))
                }
                if let torso = AngleEngine.torsoAngle(pixelFrame, side: input.displaySide) {
                    lines.append(String(format: "Torso %.0f°", torso))
                }
                if let elbow = AngleEngine.elbowAngle(pixelFrame, side: input.displaySide) {
                    lines.append(String(format: "Elbow %.0f°", elbow))
                }
                drawText(lines.joined(separator: "   "), in: ctx,
                         at: CGPoint(x: 20, y: h - 30 - w / 45), fontSize: w / 45)
            }
        }

        // Telemetry data strip along the bottom (§5.8).
        var strip: [String] = []
        if let power = input.telemetry.value(.power, at: time) {
            strip.append(String(format: "%.0f W", power))
        }
        if let cadence = input.telemetry.value(.cadence, at: time) {
            strip.append(String(format: "%.0f rpm", cadence))
        }
        if let hr = input.telemetry.value(.heartRate, at: time) {
            strip.append(String(format: "%.0f bpm", hr))
        }
        if !strip.isEmpty {
            drawText(strip.joined(separator: "   "), in: ctx,
                     at: CGPoint(x: 20, y: 20), fontSize: w / 45)
        }
    }

    private static func drawText(_ string: String, in ctx: CGContext, at point: CGPoint, fontSize: CGFloat) {
        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, fontSize, nil)
        let attributes: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: CGColor(red: 1, green: 1, blue: 1, alpha: 1),
        ]
        let attributed = CFAttributedStringCreate(nil, string as CFString, attributes as CFDictionary)!
        let line = CTLineCreateWithAttributedString(attributed)

        // Backing box for legibility.
        let bounds = CTLineGetBoundsWithOptions(line, [])
        ctx.setFillColor(CGColor(gray: 0, alpha: 0.55))
        ctx.fill(CGRect(x: point.x - 8, y: point.y - 6,
                        width: bounds.width + 16, height: bounds.height + 12))

        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: point.x, y: point.y - bounds.minY)
        CTLineDraw(line, ctx)
    }
}

/// PDF summary generation runs on the main actor (UIKit graphics renderer).
@MainActor
enum PDFExporter {
    static func exportSummary(session: FitSession, recommendations: [Recommendation],
                              previous: FitSession?) -> URL? {
        let pageRect = CGRect(x: 0, y: 0, width: 612, height: 792) // US Letter
        let renderer = UIGraphicsPDFRenderer(bounds: pageRect)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("BikeFit-\(session.viewMode.title)-\(Int(session.date.timeIntervalSince1970)).pdf")

        let titleFont = UIFont.boldSystemFont(ofSize: 22)
        let headerFont = UIFont.boldSystemFont(ofSize: 14)
        let bodyFont = UIFont.systemFont(ofSize: 11)
        let margin: CGFloat = 48

        do {
            try renderer.writePDF(to: url) { context in
                context.beginPage()
                var y: CGFloat = margin

                func draw(_ text: String, font: UIFont, color: UIColor = .black, indent: CGFloat = 0) {
                    let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
                    let rect = CGRect(x: margin + indent, y: y, width: pageRect.width - 2 * margin - indent, height: .greatestFiniteMagnitude)
                    let bounding = (text as NSString).boundingRect(
                        with: rect.size, options: [.usesLineFragmentOrigin], attributes: attributes, context: nil)
                    (text as NSString).draw(in: CGRect(origin: rect.origin, size: bounding.size), withAttributes: attributes)
                    y += bounding.height + 4
                }

                draw("BikeFit — \(session.viewMode.title) View Session", font: titleFont)
                let dateText = session.date.formatted(date: .abbreviated, time: .shortened)
                var infoParts = [dateText]
                if let bike = session.bikeProfile?.name { infoParts.append(bike) }
                if let cadence = session.cadenceRPM { infoParts.append(String(format: "%.0f rpm", cadence)) }
                infoParts.append("\(session.strokeCount) strokes")
                if let power = session.avgPower { infoParts.append(String(format: "avg %.0f W", power)) }
                if let hr = session.avgHR { infoParts.append(String(format: "avg %.0f bpm", hr)) }
                draw(infoParts.joined(separator: "  ·  "), font: bodyFont, color: .darkGray)
                y += 12

                draw("Measurements", font: headerFont)
                let previousByID = Dictionary(uniqueKeysWithValues: (previous?.metrics ?? []).map { ($0.metric, $0) })
                for metric in session.metrics {
                    var line = "\(metric.metric.displayName): \(metric.formattedValue)   (target \(metric.metric.targetText))"
                    if let prior = previousByID[metric.metric], prior.unit == metric.unit {
                        line += String(format: "   Δ vs. previous: %+.1f %@", metric.mean - prior.mean, metric.unit)
                    }
                    let color: UIColor = switch metric.status {
                    case .inRange: UIColor(red: 0, green: 0.5, blue: 0.1, alpha: 1)
                    case .below, .above: UIColor(red: 0.75, green: 0.3, blue: 0, alpha: 1)
                    case .reference: .black
                    }
                    draw(line, font: bodyFont, color: color, indent: 8)
                }
                y += 12

                if !recommendations.isEmpty {
                    draw("Recommendations", font: headerFont)
                    for rec in recommendations {
                        draw("• \(rec.title)", font: UIFont.boldSystemFont(ofSize: 11), indent: 8)
                        draw(rec.detail, font: bodyFont, color: .darkGray, indent: 20)
                    }
                    y += 12
                }

                if let note = session.adjustmentNote, !note.isEmpty {
                    draw("Adjustment", font: headerFont)
                    draw(note, font: bodyFont, indent: 8)
                }
                let tags = session.discomfortTags
                if !tags.isEmpty {
                    draw("Reported discomfort", font: headerFont)
                    draw(tags.map(\.displayName).joined(separator: ", "), font: bodyFont, indent: 8)
                }

                draw("Ranges are mainstream fitting heuristics — guidance, not gospel. Comfort and symptoms outrank textbook angles.",
                     font: UIFont.italicSystemFont(ofSize: 9), color: .gray)
            }
            return url
        } catch {
            return nil
        }
    }
}
