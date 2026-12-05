import Foundation
import SlateSyncDomain

/// Field failures are keyed by stable page-local record ID so later merges
/// can preserve the review marker without changing the raw model response.
public struct RecognitionNormalizationReport: Sendable, Equatable {
    public var degradedFields: [String: [String]] = [:]
    public init() {}
}

/// Reproduces the retained JavaScript normalization boundary before page
/// results are merged or persisted, including UTF-16-compatible field rules.
public enum RecognitionNormalizer {
    // Compiled once and shared read-only across concurrent page normalization.
    private static let scenePattern = try? NSRegularExpression(pattern: #"(\d+)\s*([A-Z]+)?"#)

    public static func normalize(_ value: JSONValue, pageNumber: Int) throws -> RecognitionSheet {
        guard case .object(let root) = value, case .array(let rows)? = root["records"] else {
            throw SlateSyncError(code: "MODEL_JSON", message: "模型返回的数据不包含 records 数组", status: 502, providerError: true)
        }
        let sheetTitle = clean(string(root["sheetTitle"]))
        let warnings: [String]
        if case .array(let values)? = root["warnings"] {
            warnings = values.compactMap { if case .string(let text) = $0 { return text }; return nil }
        } else { warnings = [] }

        let records = rows.enumerated().map { index, value -> RecognitionRecord in
            let fields: [String: JSONValue]
            if case .object(let object) = value { fields = object } else { fields = [:] }
            let confidence = RecognitionConfidence(rawValue: string(fields["confidence"]) ?? "") ?? .low
            return RecognitionRecord(
                id: "record-page-\(pageNumber)-\(index)", sourcePage: pageNumber,
                cardNumber: normalizeCard(string(fields["cardNumber"])),
                videoCode: normalizeVideo(string(fields["videoCode"])),
                scene: normalizeScene(string(fields["scene"]), width: 3),
                shot: normalizeNumber(string(fields["shot"]), width: 2),
                take: normalizeTake(string(fields["take"]), width: 2),
                takeStatus: LegacyTakeStatusAdapter.status(
                    value: string(fields["takeStatus"]),
                    legacyGoodTake: boolean(fields["goodTake"])
                ),
                description: clean(string(fields["description"])),
                comments: clean(string(fields["comments"])),
                shotSize: clean(string(fields["shotSize"])),
                cameraPosition: clean(string(fields["cameraPosition"])),
                confidence: confidence,
                reviewRequiredFields: stringArray(fields["reviewRequiredFields"])
            )
        }
        return RecognitionSheet(sheetTitle: sheetTitle, records: records, warnings: warnings)
    }

    public static func normalize(
        _ value: JSONValue,
        pageNumber: Int,
        report: inout RecognitionNormalizationReport
    ) throws -> RecognitionSheet {
        let original = try normalize(value, pageNumber: pageNumber)
        guard case .object(let root) = value,
              case .array(let rows)? = root["records"] else { return original }
        var warnings = original.warnings
        let records = original.records.enumerated().map { index, record -> RecognitionRecord in
            guard rows.indices.contains(index), case .object(let raw) = rows[index] else { return record }
            let normalized: [String: Bool] = [
                "cardNumber": record.cardNumber != nil,
                "videoCode": record.videoCode != nil,
                "scene": record.scene != nil,
                "shot": record.shot != nil,
                "take": record.take != nil,
                "takeStatus": record.takeStatus != nil,
            ]
            let degraded = normalized.keys.sorted().filter { key in
                guard normalized[key] == false, let rawValue = raw[key], rawValue != .null else { return false }
                if case .string(let text) = rawValue {
                    return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                }
                return true
            }
            guard !degraded.isEmpty else { return record }
            report.degradedFields[record.id] = degraded
            warnings.append("第 \(pageNumber) 页第 \(index + 1) 条记录的 \(degraded.joined(separator: "、")) 无法规范化，请人工核对。")
            let review = Array(Set((record.reviewRequiredFields ?? []) + degraded)).sorted()
            return RecognitionRecord(
                id: record.id, sourcePage: record.sourcePage,
                cardNumber: record.cardNumber, videoCode: record.videoCode,
                scene: record.scene, shot: record.shot, take: record.take,
                takeStatus: record.takeStatus, description: record.description,
                comments: record.comments, shotSize: record.shotSize,
                cameraPosition: record.cameraPosition, confidence: record.confidence,
                reviewRequiredFields: review
            )
        }
        return RecognitionSheet(sheetTitle: original.sheetTitle, records: records, warnings: warnings)
    }

    public static func format(_ sheet: RecognitionSheet, formats: ResolveFieldFormats) -> RecognitionSheet {
        let sceneWidth = width(formats.scene, fallback: 3)
        let shotWidth = width(formats.shot, fallback: 2)
        let takeWidth = width(formats.take, fallback: 2)
        return RecognitionSheet(sheetTitle: sheet.sheetTitle, records: sheet.records.map { record in
            RecognitionRecord(
                id: record.id, sourcePage: record.sourcePage,
                cardNumber: normalizeCard(record.cardNumber), videoCode: normalizeVideo(record.videoCode),
                scene: normalizeScene(record.scene, width: sceneWidth),
                shot: normalizeNumber(record.shot, width: shotWidth), take: normalizeTake(record.take, width: takeWidth),
                takeStatus: record.takeStatus, description: record.description, comments: record.comments,
                shotSize: record.shotSize, cameraPosition: record.cameraPosition,
                confidence: record.confidence, reviewRequiredFields: record.reviewRequiredFields,
                takeCandidates: record.takeCandidates
            )
        }, warnings: sheet.warnings)
    }

    public static func aggregateUsage(_ values: [TokenUsage?]) -> TokenUsage? {
        func total(_ keyPath: KeyPath<TokenUsage, Int?>) -> Int? {
            let numbers = values.compactMap { $0?[keyPath: keyPath] }.filter { $0 >= 0 }
            guard !numbers.isEmpty else { return nil }
            var sum = 0
            for number in numbers {
                // Provider counters can each fit Int but overflow across pages.
                // An unrepresentable total is unknown, never a wrapped count.
                let addition = sum.addingReportingOverflow(number)
                guard !addition.overflow else { return nil }
                sum = addition.partialValue
            }
            return sum
        }
        let result = TokenUsage(
            promptTokens: total(\.promptTokens), completionTokens: total(\.completionTokens),
            totalTokens: total(\.totalTokens), inputTokens: total(\.inputTokens), outputTokens: total(\.outputTokens)
        )
        return [result.promptTokens, result.completionTokens, result.totalTokens, result.inputTokens, result.outputTokens].allSatisfy { $0 == nil } ? nil : result
    }

    /// Recognition-side card identity, frozen from the old `normalizeReel`
    /// (lib/ai-client.mjs): fold case, strip every non-alphanumeric character,
    /// and never zero-pad — "A1" and "A01" are distinct physical cards. The
    /// previous Swift-only 3-digit padding collapsed them into one inheritance
    /// group; Resolve CSV keeps its own field-width rules elsewhere.
    public static func normalizeCard(_ value: String?) -> String? {
        guard let normalized = clean(value)?.uppercased() else { return nil }
        let stripped = normalized.replacingOccurrences(of: #"[^A-Z0-9]"#, with: "", options: .regularExpression)
        return stripped.isEmpty ? nil : stripped
    }

    public static func normalizeVideo(_ value: String?) -> String? {
        guard let normalized = clean(value)?.uppercased() else { return nil }
        let compact = normalized.replacingOccurrences(of: #"\s+"#, with: "", options: .regularExpression)
        let digits = compact.hasPrefix("C") ? String(compact.dropFirst()) : compact
        guard !digits.isEmpty, digits.allSatisfy(\.isNumber) else { return normalized }
        var trimmed = digits
        while trimmed.count > 3, trimmed.first == "0" { trimmed.removeFirst() }
        guard trimmed.count <= 3 else { return nil }
        let padded = String(repeating: "0", count: 3 - trimmed.count) + trimmed
        return padded.first == "0" ? "C" + padded : nil
    }

    public static func normalizeScene(_ value: String?, width: Int) -> String? {
        guard let normalized = clean(ResolveCSVNormalization.chineseNumeralsToArabic(value))?.uppercased() else { return nil }
        let regex = scenePattern
        let range = NSRange(normalized.startIndex..., in: normalized)
        let parts = (regex?.matches(in: normalized, range: range) ?? []).compactMap { match -> String? in
            guard let numberRange = Range(match.range(at: 1), in: normalized), let number = Int(normalized[numberRange]), number < 1_000_000 else { return nil }
            let suffix = match.range(at: 2).location == NSNotFound ? "" : Range(match.range(at: 2), in: normalized).map { String(normalized[$0]) } ?? ""
            return suffix.isEmpty ? String(number) : "\(number)\(suffix)"
        }
        guard !parts.isEmpty else { return nil }
        if parts.count > 1 || parts[0].contains(where: \.isLetter) { return parts.joined(separator: " / ") }
        return String(repeating: "0", count: max(0, width - parts[0].count)) + parts[0]
    }

    private static func normalizeTake(_ value: String?, width: Int) -> String? {
        ResolveCSVNormalization.compoundTake(value) ?? normalizeNumber(value, width: width)
    }

    public static func normalizeNumber(_ value: String?, width: Int) -> String? {
        guard let text = clean(ResolveCSVNormalization.chineseNumeralsToArabic(value)),
              let match = text.firstMatch(of: /\d+/), let number = Int(match.output), number < 1_000_000 else { return nil }
        let digits = String(number)
        return String(repeating: "0", count: max(0, width - digits.count)) + digits
    }

    public static func materialKey(_ record: RecognitionRecord) -> String? {
        guard let card = normalizeCard(record.cardNumber), let video = normalizeVideo(record.videoCode) else { return nil }
        return card + video
    }

    public static func videoOrdinal(_ value: String?) -> Int? {
        guard let value = normalizeVideo(value) else { return nil }
        return Int(value.dropFirst())
    }

    private static func clean(_ value: String?) -> String? {
        guard let value else { return nil }
        let result = value.precomposedStringWithCompatibilityMapping.trimmingCharacters(in: .whitespacesAndNewlines)
        return result.isEmpty ? nil : result
    }

    private static func width(_ value: String, fallback: Int) -> Int {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return (1...6).contains(text.count) && text.allSatisfy { $0 == "X" } ? text.count : fallback
    }

    private static func string(_ value: JSONValue?) -> String? { if case .string(let text)? = value { return text }; return nil }
    private static func boolean(_ value: JSONValue?) -> Bool? { if case .boolean(let flag)? = value { return flag }; return nil }
    private static func stringArray(_ value: JSONValue?) -> [String]? {
        guard case .array(let values)? = value else { return nil }
        let result = values.compactMap(string)
        return result.isEmpty ? nil : Array(NSOrderedSet(array: result)) as? [String]
    }
}
