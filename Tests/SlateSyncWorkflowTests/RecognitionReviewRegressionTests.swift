import SlateSyncDomain
@testable import SlateSyncWorkflow
import XCTest

/// Regression freeze for the swift-rewrite review findings:
/// duplicate review keys must not trap (old merge tolerated duplicates),
/// and card identity must follow the old `normalizeReel` rule — clean case
/// and separators, never zero-pad — so "A1" and "A01" stay distinct cards.
final class RecognitionReviewRegressionTests: XCTestCase {
    private func record(id: String, card: String, clip: String, scene: String?, shot: String? = nil, take: String? = nil) -> RecognitionRecord {
        .init(id: id, sourcePage: 1, cardNumber: card, videoCode: clip, scene: scene, shot: shot, take: take, confidence: .high)
    }

    func testCachedSortKeysPreserveLegacyOrderForLargeRecognitionSheet() {
        // Compare with the retained comparator, including stable missing keys;
        // cached decorations must not alter physical-card identity or ordering.
        var records = (0..<2_000).reversed().map {
            record(id: "r-\($0)", card: "a-\($0)", clip: "C001", scene: "001")
        }
        records += [record(id: "missing-1", card: "", clip: "", scene: nil),
                    record(id: "missing-2", card: "", clip: "", scene: nil)]
        let expected = records.enumerated().sorted {
            let left = RecognitionNormalizer.materialKey($0.element) ?? "~"
            let right = RecognitionNormalizer.materialKey($1.element) ?? "~"
            return left != right ? left < right : $0.offset < $1.offset
        }.map { $0.element.id }
        let merged = RecognitionPostprocessor.mergeHighAccuracy(.init(records: records), .init(records: []))
        XCTAssertEqual(merged.result.records.map(\.id), expected)
        XCTAssertEqual(merged.result.records.suffix(2).map(\.id), ["missing-1", "missing-2"])
    }

    // MARK: - #1 applyReview duplicate-key crash

    func testApplyReviewKeepsFirstDuplicateReviewKeyAndWarns() {
        let primary = RecognitionSheet(records: [record(id: "p", card: "A001", clip: "C001", scene: "001", shot: "01", take: "01")])
        let audit = RecognitionSheet(records: [record(id: "a", card: "A001", clip: "C001", scene: "002", shot: "01", take: "02")])
        let merge = RecognitionPostprocessor.mergeHighAccuracy(primary, audit)
        XCTAssertEqual(merge.conflicts.count, 1)
        // Keep the first record identity, but conflicting duplicate readings
        // cannot turn response ordering into a successful field adjudication.
        let review = RecognitionSheet(records: [
            record(id: "r1", card: "A001", clip: "C001", scene: "101", shot: "01", take: "01"),
            record(id: "r2", card: "A001", clip: "C001", scene: "202", shot: "01", take: "03"),
        ])
        let reviewed = RecognitionPostprocessor.applyReview(merge, review: review)
        XCTAssertEqual(reviewed.records.first?.takeCandidates, ["01", "02", "03"])
        XCTAssertNil(reviewed.records.first?.take)
        let resolved = RecognitionPostprocessor.applyReview(merge, review: primary)
        XCTAssertNil(resolved.records.first?.takeCandidates)
        XCTAssertEqual(resolved.records.first?.take, "01")
        XCTAssertNil(reviewed.records.first?.scene)
        XCTAssertTrue(reviewed.records.first?.reviewRequiredFields?.contains("scene") == true)
        // Opposing readings may come from duplicates entirely inside the audit pass.
        let auditConflict = RecognitionPostprocessor.mergeHighAccuracy(primary, .init(records: [primary.records[0], audit.records[0]]))
        let uncertain = RecognitionPostprocessor.applyReview(auditConflict, review: .init(records: []))
        XCTAssertEqual(uncertain.records.first?.takeCandidates, ["01", "02"])
        XCTAssertTrue(reviewed.warnings.contains { $0.contains("重复") && $0.contains("冲突") })
    }

    func testApplyReviewSkipsRecordsWithoutMaterialKeyAndWarns() {
        let primary = RecognitionSheet(records: [record(id: "p", card: "A001", clip: "C001", scene: "001", shot: "01", take: "01")])
        let audit = RecognitionSheet(records: [record(id: "a", card: "A001", clip: "C001", scene: "002", shot: "01", take: "01")])
        let merge = RecognitionPostprocessor.mergeHighAccuracy(primary, audit)
        let review = RecognitionSheet(records: [
            record(id: "r1", card: "", clip: "", scene: "101"),
            record(id: "r2", card: "A001", clip: "C001", scene: "102", shot: "01", take: "01"),
        ])
        let reviewed = RecognitionPostprocessor.applyReview(merge, review: review)
        XCTAssertEqual(reviewed.records.first?.scene, "102")
        XCTAssertTrue(reviewed.warnings.contains { $0.contains("缺少有效卷号或视频码") }, "缺键复核记录应产生警告：\(reviewed.warnings)")
    }

    // Physical-card separation is checked through mergePages below; no separate key-wrapper test.

    func testCardIdentityFollowsOldNormalizeReel() {
        XCTAssertEqual(RecognitionNormalizer.normalizeCard("A1"), "A1")
        XCTAssertEqual(RecognitionNormalizer.normalizeCard("A01"), "A01")
        XCTAssertEqual(RecognitionNormalizer.normalizeCard("ａ-10"), "A10")
        XCTAssertEqual(RecognitionNormalizer.normalizeCard("a_01"), "A01")
        XCTAssertEqual(RecognitionNormalizer.normalizeCard("a 1"), "A1")
        XCTAssertNil(RecognitionNormalizer.normalizeCard("///"))
        XCTAssertNil(RecognitionNormalizer.normalizeCard(nil))
    }

    func testInheritKeepsA1AndA01AsDistinctCards() {
        let first = record(id: "r1", card: "A1", clip: "C001", scene: "001", shot: "01", take: "01")
        let second = record(id: "r2", card: "A01", clip: "C001", scene: nil, shot: nil)
        let merged = RecognitionPostprocessor.mergePages([(1, .init(records: [first, second]))], accuracy: .standard, formats: .init())
        // mergePages rewrites ids by page position; output order follows input.
        XCTAssertEqual(merged.records.count, 2)
        let a1 = merged.records[0]
        let a01 = merged.records[1]
        XCTAssertEqual(a1.cardNumber, "A1")
        XCTAssertEqual(a01.cardNumber, "A01")
        // Distinct physical cards: the unpadded A01 record must not inherit
        // scene/shot from the A1 record (old normalizeReel kept them apart).
        XCTAssertNil(a01.scene, "A01 与 A1 是不同物理卡，不得跨卡继承场/镜：\(a01)")
        XCTAssertNil(a01.shot)
        XCTAssertFalse(merged.warnings.contains { $0.contains("A01") && $0.contains("继承") }, "不应出现 A01 的继承警告：\(merged.warnings)")
    }

    func testInheritSortTiebreaksBySourceIndex() {
        // Same page, same card, duplicate clip: inheritance must follow input
        // order deterministically (old sort ended with `left.index - right.index`).
        let first = record(id: "r1", card: "A1", clip: "C001", scene: "001", shot: "01", take: "01")
        let duplicate = record(id: "r2", card: "A1", clip: "C001", scene: nil, shot: nil)
        let merged = RecognitionPostprocessor.mergePages([(1, .init(records: [first, duplicate]))], accuracy: .standard, formats: .init())
        let inherited = merged.records[1]
        XCTAssertEqual(inherited.scene, "001", "同键重复记录应按输入顺序继承：\(inherited)")
        XCTAssertEqual(inherited.shot, "01")
    }

    func testRepairGroupsAlsoTiebreakBySourceIndex() throws {
        // The repair pass groups by card identity and sorts by clip ordinal;
        // duplicate clips must keep input order there too.
        let sandwich = [
            record(id: "r1", card: "A1", clip: "C001", scene: "001", shot: "17", take: "01"),
            record(id: "r2", card: "A1", clip: "C002", scene: "001", shot: "99", take: "99"),
            record(id: "r3", card: "A1", clip: "C003", scene: "001", shot: "17", take: "03"),
        ]
        let merged = RecognitionPostprocessor.mergePages([(1, .init(records: sandwich))], accuracy: .standard, formats: .init())
        let repaired = merged.records.first { $0.videoCode == "C002" }
        XCTAssertEqual(repaired?.shot, "17")
        XCTAssertEqual(repaired?.take, "02")
        XCTAssertTrue(merged.warnings.contains { $0.contains("校正") }, "夹心行应被校正：\(merged.warnings)")
        // A subdivided Take is deliberate, even between two ordinary numbers.
        let input = JSONValue.object(["records": .array([.object([
            "cardNumber": .string("A1"), "videoCode": .string("C002"),
            "scene": .string("001"), "shot": .string("17"), "take": .string("1-2")
        ])])])
        let compound = try XCTUnwrap(RecognitionNormalizer.normalize(input, pageNumber: 1).records.first)
        let kept = RecognitionPostprocessor.mergePages([(1, .init(records: [sandwich[0], compound, sandwich[2]]))],
                                                        accuracy: .standard, formats: .init())
        XCTAssertEqual(kept.records[1].take, "1-2")
    }
}
