import CoreGraphics
import CoreText
import Foundation
import SlateSyncDomain

/// Vertical sheets put four printed camera labels in one video-code column.
struct VerticalCameraGrid {
    let left: Double
    let firstCenter: Double
    let pitch: Double
    let groups: Int

    private struct Anchor {
        let x: Double
        let y: Double
        let camera: Int
    }

    init?(_ full: OCRViewEvidence) {
        guard full.viewType == .full else { return nil }
        // Validate normalized geometry once before converting any slot to Int.
        let blocks = full.blocks.filter {
            let b = $0.bboxNormalized
            return b.count == 4 && b.allSatisfy { (0...1).contains($0) } && b[0] < b[2] && b[1] < b[3]
        }
        let anchors = blocks.compactMap { block -> Anchor? in
            let box = block.bboxNormalized
            let text = block.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let match = text.firstMatch(of: /^([A-D])\s*[机機肌札乩]/),
                  let camera = match.1.utf8.first else { return nil }
            return Anchor(x: box[0], y: (box[1] + box[3]) / 2, camera: Int(camera - 65))
        }
        guard anchors.count >= 5 else { return nil }
        // Horizontal camera headers do not recur at the same x down the page.
        let medianX = anchors.map(\.x).sorted()[anchors.count / 2]
        let band = anchors.filter { abs($0.x - medianX) < 0.012 }
        guard band.count >= 5, anchors.count - band.count <= 1 else { return nil }
        let ordered = band.sorted { $0.y < $1.y }
        guard Set(ordered.map(\.camera)).count >= 3 else { return nil }
        // The difference between printed letters tells how many subrows
        // separate two anchors, even when Vision misses an intervening label.
        let gaps = zip(ordered, ordered.dropFirst()).compactMap { a, b -> Double? in
            let steps = (b.camera - a.camera + 4) % 4
            let distance = (b.y - a.y) / Double(steps == 0 ? 4 : steps)
            return (0.006...0.10).contains(distance) ? distance : nil
        }.sorted()
        guard gaps.count >= 3 else { return nil }
        let shortPitch = gaps[gaps.count / 2]
        let first = ordered[0]
        func consistentAnchors(_ estimate: Double) -> [(slot: Int, y: Double)] {
            let origin = first.y - Double(first.camera) * estimate
            return ordered.compactMap { anchor in
                let slot = Int(((anchor.y - origin) / estimate).rounded())
                guard slot >= 0, slot % 4 == anchor.camera,
                      abs(origin + Double(slot) * estimate - anchor.y) < estimate * 0.27 else { return nil }
                return (slot, anchor.y)
            }
        }
        func wellSupported(_ observations: [(slot: Int, y: Double)]) -> Bool {
            observations.count >= 5 && Double(observations.count) >= Double(ordered.count) * 0.85
                && Set(observations.map { $0.slot % 4 }).count >= 3
                && Set(observations.map(\.slot)).count == observations.count
        }
        var inliers = consistentAnchors(shortPitch)
        if !wellSupported(inliers) {
            // The centers of different printed letters can have different
            // offsets. Compare the same letter several groups apart to avoid
            // accumulating that bias over the height of the page.
            let pitches = (0..<4).compactMap { camera -> Double? in
                guard let head = ordered.first(where: { $0.camera == camera }),
                      let tail = ordered.last(where: { $0.camera == camera }) else { return nil }
                let span = tail.y - head.y
                let steps = 4 * (span / (4 * shortPitch)).rounded()
                guard steps >= 8, abs(span / shortPitch - steps) < 1 else { return nil }
                return span / steps
            }.sorted()
            guard pitches.count >= 2 else { return nil }
            inliers = consistentAnchors(pitches[pitches.count / 2])
            guard wellSupported(inliers) else { return nil }
        }
        let count = Double(inliers.count)
        let avgSlot = Double(inliers.reduce(0) { $0 + $1.slot }) / count
        let avgY = inliers.reduce(0) { $0 + $1.y } / count
        let variance = inliers.reduce(0.0) { $0 + pow(Double($1.slot) - avgSlot, 2) }
        guard variance > 0 else { return nil }
        let fitted = inliers.reduce(0.0) { $0 + (Double($1.slot) - avgSlot) * ($1.y - avgY) } / variance
        let center = avgY - fitted * avgSlot
        let x = ordered.map(\.x).sorted()[ordered.count / 2]
        guard fitted > 0, center > fitted / 2, center < 0.45,
              inliers.allSatisfy({ abs(center + Double($0.slot) * fitted - $0.y) < fitted * 0.28 }) else { return nil }
        // A clearly positioned but contradictory printed letter can mean that
        // the sheet changes layout. Do not label that group from its neighbours.
        for anchor in ordered {
            let offset = (anchor.y - center) / fitted
            let slot = Int(offset.rounded())
            if slot >= 0, abs(offset - Double(slot)) < 0.22, slot % 4 != anchor.camera { return nil }
        }
        // Include imperfectly transcribed printed labels at the bottom; never
        // extend the grid into an unsupported following group.
        let slots = blocks.compactMap { block -> Int? in
            let box = block.bboxNormalized
            guard abs(box[0] - x) < 0.012 else { return nil }
            let y = (box[1] + box[3]) / 2
            let slot = Int(((y - center) / fitted).rounded())
            guard slot >= 0, box[3] - box[1] < fitted * 0.95,
                  abs(y - center - Double(slot) * fitted) < fitted * 0.31 else { return nil }
            return slot
        }
        guard let last = slots.max() else { return nil }
        let groups = last / 4 + 1
        guard (2...20).contains(groups), center + Double(4 * groups - 1) * fitted < 1,
              let lastAnchor = inliers.last, last - lastAnchor.slot < 5 else { return nil }
        // The first reliably spelled label may be in the second group. To
        // include an earlier group, require multiple witnesses at its fitted
        // subrow centers and at least one letter in the correct camera phase.
        // A lone title, a reel number or an empty margin cannot extend it.
        var leadingGroups = 0
        while groups + leadingGroups < 20 {
            let earlier = center - Double(4 * (leadingGroups + 1)) * fitted
            guard earlier > fitted / 2 else { break }
            var phases = Set<Int>(), named = Set<Int>(), contradiction = false
            for block in blocks where abs(block.bboxNormalized[0] - x) < 0.012 {
                let box = block.bboxNormalized
                guard box[3] - box[1] < fitted * 0.95 else { continue }
                let position = ((box[1] + box[3]) / 2 - earlier) / fitted
                let phase = Int(position.rounded())
                guard (0..<4).contains(phase), abs(position - Double(phase)) < 0.27 else { continue }
                let label = block.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if let match = label.firstMatch(of: /^([A-D])(?:[^A-Za-z0-9]|$)/), let letter = match.1.utf8.first {
                    if Int(letter - 65) == phase { named.insert(phase); phases.insert(phase) }
                    else { contradiction = true }
                } else if label.prefix(3).contains("机") || label.prefix(3).contains("機") {
                    phases.insert(phase)
                }
            }
            guard !contradiction, !named.isEmpty, phases.count >= 3 else { break }
            leadingGroups += 1
        }
        self.left = x
        self.firstCenter = center - Double(4 * leadingGroups) * fitted
        self.pitch = fitted
        self.groups = groups + leadingGroups
    }

    /// Look between the divider after the printed camera label and the next
    /// divider. Exclude the preprinted C0 and the rules before measuring ink.
    func inspectCells(in image: CGImage, operation: MediaOperation) throws -> (inked: [String], overflow: [Int: Int]) {
        let w = image.width, h = image.height, spacing = pitch * Double(h)
        let bitmap = try PreparedImageEncoder.context(width: w, height: h)
        bitmap.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let data = bitmap.data else { throw MediaFailure.invalidInput }
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        let strideBytes = bitmap.bytesPerRow
        func dark(_ x: Int, _ y: Int, _ level: Int) -> Bool {
            let i = y * strideBytes + 4 * x
            return 299 * Int(pixels[i]) + 587 * Int(pixels[i + 1]) + 114 * Int(pixels[i + 2]) < level * 1000
        }
        var cells: [String] = []
        var overflow: [Int: Int] = [:]
        let leftX = Int((left * Double(w)).rounded())
        let leftLimit = max(1, Int((Double(leftX) - 0.5 * spacing).rounded()))
        let rightLimit = min(w - 1, Int((Double(leftX) + 3.3 * spacing).rounded()))
        guard leftLimit < rightLimit else { return (cells, overflow) }
        // The code column follows the narrow printed camera-label column.
        // Look for rules spanning neighbouring subrows so that a handwritten
        // vertical stroke cannot easily be mistaken for a full cell divider.
        func codeBounds(at y: Double) -> (Int, Int)? {
            let top = max(0, Int(max((firstCenter - pitch * 0.44) * Double(h), y - 1.55 * spacing).rounded()))
            let bottom = min(h, Int(min((firstCenter + (Double(groups * 4 - 1) + 0.44) * pitch) * Double(h), y + 1.55 * spacing).rounded()))
            let rows = stride(from: top, to: bottom, by: 2)
            let minimum = Double((bottom - top + 1) / 2) * 0.70
            var boundaries: [Int] = [], start: Int?
            for x in leftLimit...rightLimit {
                var n = 0
                if x < rightLimit {
                    for yy in rows where dark(x, yy, 170) || dark(x - 1, yy, 170) || dark(x + 1, yy, 170) { n += 1 }
                }
                if Double(n) > minimum {
                    if start == nil { start = x }
                } else if let first = start {
                    boundaries.append((first + x - 1) / 2)
                    start = nil
                }
            }
            guard let base = boundaries.indices.min(by: { abs(boundaries[$0] - leftX) < abs(boundaries[$1] - leftX) }),
                  base + 2 < boundaries.count, abs(Double(boundaries[base] - leftX)) < spacing * 0.48 else { return nil }
            return (boundaries[base + 1], boundaries[base + 2])
        }
        for slot in 0..<(groups * 4) {
            try operation.check()
            let address = String(slot / 4 + 1) + ["A", "B", "C", "D"][slot % 4]
            let y = (firstCenter + Double(slot) * pitch) * Double(h)
            guard let (lo, hi) = codeBounds(at: y) else {
                continue
            }
            let width = Double(hi - lo)
            // Sample past the preprinted C0, clear of the enclosing strokes.
            guard width > spacing * 0.5, width < spacing * 3.3 else {
                continue
            }
            let x1 = Int((Double(lo) + width * 0.34).rounded()), x2 = Int((Double(hi) - width * 0.07).rounded())
            let y1 = max(0, Int((y - 0.37 * spacing).rounded())), y2 = min(h, Int((y + 0.37 * spacing).rounded()))
            guard x2 > x1, y2 > y1 else { continue }
            var ink = 0
            for yy in y1..<y2 {
                for xx in x1..<x2 where dark(xx, yy, 166) { ink += 1 }
            }
            let fraction = Double(ink) / Double((x2 - x1) * (y2 - y1))
            // Only positive observations become hints. A faint or missing
            // mark is never proof of an empty cell.
            guard fraction >= 0.012 else { continue }
            cells.append(address)
            // A handwritten range separator can cross the right rule. Include
            // its continuation only when a stroke visibly joins the two sides.
            let radius = max(3, Int(spacing * 0.10))
            if hi > radius, hi + radius < w, y2 - y1 > 2,
               ((y1 + 1)..<(y2 - 1)).contains(where: { yy in
                   ((hi - radius)...(hi + radius)).allSatisfy { xx in
                       dark(xx, yy, 165) || dark(xx, yy - 1, 165) || dark(xx, yy + 1, 165)
                   }
               }) {
                overflow[slot] = min(w, hi + Int(width))
            }
        }
        return (cells, overflow)
    }
}

public enum VerticalCameraIndex {
    /// The second view is a labelled copy of original pixels. Each cell keeps
    /// its printed camera glyph, allowing a reader to reject a misaligned crop.
    public static func make(full: PreparedImage, evidence: OCRViewEvidence, operation: MediaOperation) throws -> VerticalCameraReference? {
        guard let grid = VerticalCameraGrid(evidence) else { return nil }
        try operation.check()
        let source = try ImageRasterizer.decode(full.jpeg, maximum: 3000)
        let w = Double(source.width), h = Double(source.height), pitch = grid.pitch * h
        let top = Int((grid.firstCenter * h - pitch / 2).rounded(.down))
        guard top > 0, let header = source.cropping(to: CGRect(x: 0, y: 0, width: source.width, height: top)) else { return nil }
        let cellW = 310, cellH = 80, width = cellW * 4
        // Enlarge both halves of the header separately. Card numbers are often
        // handwritten over the top border and disappear in a whole-page overview.
        let halfWidth = min(source.width, Int(ceil(w * 0.54)))
        let headerH = min(280, max(1, Int(Double(top * width) / Double(halfWidth))))
        let height = 2 * (headerH + 4) + 10 + grid.groups * cellH
        let ctx = try PreparedImageEncoder.context(width: width, height: height)
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let headerW = min(Double(width), Double(headerH * halfWidth) / Double(top))
        for (i, x) in [0, source.width - halfWidth].enumerated() {
            guard let half = header.cropping(to: CGRect(x: x, y: 0, width: halfWidth, height: top)) else { return nil }
            ctx.draw(half, in: CGRect(x: 0, y: Double(height - (i + 1) * (headerH + 4)), width: headerW, height: Double(headerH)))
        }
        let inspection = try grid.inspectCells(in: source, operation: operation)
        let font = CTFontCreateWithName("Menlo" as CFString, 22, nil)
        for slot in 0..<(grid.groups * 4) {
            try operation.check()
            let row = slot / 4, column = slot % 4
            let y = (grid.groups - row - 1) * cellH
            let cropLeft = grid.left * w - pitch * 0.22
            let cropWidth = max(pitch * 3.07, Double(inspection.overflow[slot] ?? 0) - cropLeft)
            let rect = CGRect(x: cropLeft, y: grid.firstCenter * h + Double(slot) * pitch - pitch * 0.46,
                              width: cropWidth, height: pitch * 0.92).integral
            guard CGRect(x: 0, y: 0, width: w, height: h).contains(rect), let crop = source.cropping(to: rect) else { return nil }
            let x = column * cellW
            ctx.setStrokeColor(gray: 0.65, alpha: 1)
            ctx.stroke(CGRect(x: x, y: y, width: cellW, height: cellH))
            ctx.textPosition = CGPoint(x: x + 5, y: y + 28)
            let label = String(row + 1) + ["A", "B", "C", "D"][column]
            let text = NSAttributedString(string: label, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
            CTLineDraw(CTLineCreateWithAttributedString(text), ctx)
            let scale = min(Double(cellW - 75) / rect.width, Double(cellH - 8) / rect.height, 1.5)
            ctx.draw(crop, in: CGRect(x: Double(x + 66), y: Double(y) + (Double(cellH) - rect.height * scale) / 2,
                                      width: rect.width * scale, height: rect.height * scale))
        }
        let jpeg = try PreparedImageEncoder.encodeResized(PreparedImageEncoder.image(ctx), quality: 0.89)
        // The left header crop is large enough for the often-overlapping
        // handwritten reels. The index also retains the whole header in two
        // strips, including numbers written farther to the right.
        let focusWidth = min(source.width, Int(max(0.42, grid.left + 0.24) * w))
        guard let focus = header.cropping(to: CGRect(x: 0, y: 0, width: focusWidth, height: header.height)) else { return nil }
        let headerJPEG = try PreparedImageEncoder.encode(focus, maximum: min(2600, focusWidth * 2), quality: 0.94, upscale: true)
        return .init(image: jpeg, groupCount: grid.groups, inkedCells: inspection.inked, header: headerJPEG)
    }
}
