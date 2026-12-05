import CoreGraphics
import Foundation
import ImageIO
import SlateSyncDomain
@testable import SlateSyncMedia
import XCTest

final class RecognitionPageImagingTests: XCTestCase {
    func testVerticalCameraReferenceKeepsTheMarkedSubrowInItsCameraColumn() throws {
        // Three four-camera groups, with one red mark only in group 2's C cell.
        let context = try PreparedImageEncoder.context(width: 800, height: 800)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 800, height: 800))
        // Printed dividers enclose the camera label and the video-code cell.
        // The repeated preprint on the left must not count as handwritten ink.
        context.setFillColor(gray: 0.15, alpha: 1)
        for x in [117, 139, 203] { context.fill(CGRect(x: x, y: 210, width: 2, height: 500)) }
        for slot in 0..<12 {
            context.fill(CGRect(x: 144, y: 800 - 161 - slot * 32, width: 8, height: 4))
        }
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 165, y: 800 - 364, width: 28, height: 22))
        // A range dash crosses the divider; its terminal digit is beyond
        // the usual cell crop. Both must appear in the same verification tile.
        context.fill(CGRect(x: 193, y: 800 - 354, width: 26, height: 3))
        context.setFillColor(red: 1, green: 0, blue: 1, alpha: 1)
        context.fill(CGRect(x: 228, y: 800 - 363, width: 8, height: 20))
        // Two other known cells bracket 2C on different axes.
        context.setFillColor(red: 0, green: 1, blue: 0, alpha: 1)
        context.fill(CGRect(x: 165, y: 800 - 268, width: 28, height: 22)) // 1D
        context.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        context.fill(CGRect(x: 165, y: 800 - 428, width: 28, height: 22)) // 3A
        let image = try PreparedImageEncoder.encodeResized(PreparedImageEncoder.image(context), quality: 0.95)
        let labels = ["A机", "B机", "C机", "D机"]
        func evidence(horizontal: Bool, conflictingSlot: Int? = nil) -> OCRViewEvidence {
            let blocks: [OCRTextBlock] = (0..<12).map { slot in
                let y = horizontal ? 0.1 : 0.2 + Double(slot) * 0.04
                let x = horizontal ? 0.15 + Double(slot % 4) * 0.18 : 0.15
                let camera = labels[(slot + (slot == conflictingSlot ? 1 : 0)) % 4]
                return .init(order: slot, text: camera, confidence: 0.9, bbox: [],
                             bboxNormalized: [x, y - 0.008, x + 0.02, y + 0.008])
            }
            return .init(viewIndex: 0, viewType: .full, width: 800, height: 800, blocks: blocks)
        }
        XCTAssertNil(try VerticalCameraIndex.make(full: image, evidence: evidence(horizontal: true), operation: .init()))
        XCTAssertNil(VerticalCameraGrid(evidence(horizontal: false, conflictingSlot: 6)),
                     "A contradictory printed camera cannot be relabelled from its neighbours")
        let reference = try XCTUnwrap(VerticalCameraIndex.make(full: image, evidence: evidence(horizontal: false), operation: .init()))
        XCTAssertEqual(reference.groupCount, 3)
        XCTAssertEqual(reference.inkedCells, ["1D", "2C", "3A"])
        let cg = try ImageRasterizer.decode(reference.image.jpeg)
        let bitmap = try PreparedImageEncoder.context(width: cg.width, height: cg.height)
        bitmap.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        let pixels = try XCTUnwrap(bitmap.data).assumingMemoryBound(to: UInt8.self)
        var marks = [[CGPoint]](repeating: [], count: 3)
        var rangeSuffix: CGPoint?
        for y in 0..<cg.height {
            for x in 0..<cg.width {
                let i = y * bitmap.bytesPerRow + x * 4
                if pixels[i] > 180 && pixels[i + 1] < 70 && pixels[i + 2] > 180 {
                    rangeSuffix = CGPoint(x: x, y: y)
                }
                for c in 0..<3 where pixels[i + c] > 180 && pixels[i + (c + 1) % 3] < 70 && pixels[i + (c + 2) % 3] < 70 {
                    marks[c].append(CGPoint(x: x, y: y))
                }
            }
        }
        let red = try XCTUnwrap(marks[0].first)
        let suffix = try XCTUnwrap(rangeSuffix)
        XCTAssertGreaterThan(suffix.x, red.x)
        let green = try XCTUnwrap(marks[1].first)
        let blue = try XCTUnwrap(marks[2].first)
        XCTAssertLessThan(blue.x, red.x); XCTAssertLessThan(red.x, green.x)
        XCTAssertLessThan(green.y, red.y); XCTAssertLessThan(red.y, blue.y)
    }

    func testPixelRulesRetainKnownTableBoundaries() throws {
        let letters = ["A", "B", "C", "D"]
        let anchors: [OCRTextBlock] = (0..<28).map { slot in
            let center = 0.1 + Double(slot) * 0.03 + Double(slot % 4) * 0.0012
            return .init(order: slot, text: letters[slot % 4] + "机", confidence: 0.9, bbox: [],
                         bboxNormalized: [0.15, center - 0.008, 0.17, center + 0.008])
        }
        let longPage = OCRViewEvidence(viewIndex: 0, viewType: .full, width: 1000, height: 1000, blocks: anchors)
        XCTAssertEqual(VerticalCameraGrid(longPage)?.groups, 7, "OCR glyph-center offsets must not accumulate across groups")
        // Vision missed the full Chinese label in all four first-group cells,
        // but still saw two camera suffixes and D at the correct vertical phase.
        let weakerLabels = ["M机CO", "?", "（机CO", "D～"]
        let partial = anchors.enumerated().map { index, block in
            index < 4 ? OCRTextBlock(order: index, text: weakerLabels[index], confidence: 0.35,
                                     bbox: [], bboxNormalized: block.bboxNormalized) : block
        }
        let leading = OCRViewEvidence(viewIndex: 0, viewType: .full, width: 1000, height: 1000, blocks: partial)
        XCTAssertEqual(VerticalCameraGrid(leading)?.groups, 7)

        let context = try PreparedImageEncoder.context(width: 800, height: 800)
        context.setStrokeColor(CGColor(gray: 0, alpha: 1))
        context.setLineWidth(3)
        for x in [160, 640] {
            context.move(to: CGPoint(x: x, y: 200)); context.addLine(to: CGPoint(x: x, y: 600))
        }
        for y in [200, 600] {
            context.move(to: CGPoint(x: 160, y: y)); context.addLine(to: CGPoint(x: 640, y: y))
        }
        context.strokePath()
        let geometry = try TableRuleDetector.detect(PreparedImageEncoder.image(context), operation: .init())
        for y in [0.25, 0.75] {
            XCTAssertTrue(geometry.rules.contains { $0.axis == .horizontal && abs($0.position - y) < 0.01 && $0.start < 0.21 && $0.end > 0.79 })
        }
        for x in [0.2, 0.8] {
            XCTAssertTrue(geometry.rules.contains { $0.axis == .vertical && abs($0.position - x) < 0.01 })
        }
    }

    func testPNGUsesOriginalPixelsAndSeparateCacheIdentity() throws {
        let context = try PreparedImageEncoder.context(width: 400, height: 400)
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: 100, y: 100, width: 200, height: 200))
        let raster = try PreparedImageEncoder.image(context)
        let region = try PageRegion(left: 0.25, top: 0.25, right: 0.75, bottom: 0.75)
        let png = try RecognitionPageImaging.makeView(raster, region: region, maximum: 3000, quality: 0.92,
                                                    lossless: true, operation: .init())
        let jpeg = try RecognitionPageImaging.makeView(raster, region: region, maximum: 3000, quality: 0.92,
                                                     lossless: false, operation: .init())
        XCTAssertEqual(png.image, jpeg.image)
        XCTAssertEqual(png.localOCR.format, .png)
        let decoded = try ImageRasterizer.decode(png.localOCR.bytes)
        XCTAssertEqual(decoded.width, 200); XCTAssertEqual(decoded.height, 200)
        XCTAssertEqual(png.mapping.pageRegion(for: .full), region)
        let pixels = try PreparedImageEncoder.context(width: 200, height: 200)
        pixels.draw(decoded, in: CGRect(x: 0, y: 0, width: 200, height: 200))
        let data = try XCTUnwrap(pixels.data).assumingMemoryBound(to: UInt8.self)
        let center = 100 * pixels.bytesPerRow + 100 * 4
        XCTAssertEqual(data[center], 0); XCTAssertEqual(data[center + 1], 0); XCTAssertEqual(data[center + 2], 0)
        XCTAssertNotEqual(try OCRResultCache.key(image: png.localOCR, engine: .vision, settings: .init(), session: "A"),
                          try OCRResultCache.key(image: jpeg.localOCR, engine: .vision, settings: .init(), session: "A"))
        let canceled = MediaOperation(); canceled.cancel()
        XCTAssertThrowsError(try RecognitionPageImaging.makeView(raster, region: region, maximum: 3000,
                                                                quality: 0.92, lossless: true, operation: canceled))
    }
}
