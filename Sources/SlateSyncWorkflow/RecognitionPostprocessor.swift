import Foundation
import SlateSyncDomain

public enum RecognitionPostprocessor {
    public struct HighAccuracyMerge: Sendable {
        public let result: RecognitionSheet
        public let conflicts: [Conflict]
        public let auditOnlyKeys: [String]
    }
    public struct Conflict: Sendable {
        public let key: String
        public let fields: [String]
        public let primary: RecognitionRecord
        public let audit: RecognitionRecord
    }

    public static func mergePages(
        _ pages: [(pageNumber: Int, sheet: RecognitionSheet)],
        accuracy: ProjectSettings.AccuracyMode,
        formats: ResolveFieldFormats,
        verifiedCameras: [Int: [String?]] = [:]
    ) -> RecognitionSheet {
        var records: [RecognitionRecord] = []
        var warnings: [String] = []
        var title: String?
        var bindings: [(Int, String?)] = []
        for page in pages.sorted(by: { $0.pageNumber < $1.pageNumber }) {
            if title == nil { title = page.sheet.sheetTitle }
            if page.sheet.records.isEmpty { warnings.append("第 \(page.pageNumber) 页未识别到任何视频码。") }
            for (index, source) in page.sheet.records.enumerated() {
                if let reels = verifiedCameras[page.pageNumber] {
                    bindings.append((records.count, reels.count == page.sheet.records.count ? reels[index] : nil))
                }
                records.append(copy(source, id: "record-page-\(page.pageNumber)-\(index)", sourcePage: page.pageNumber))
            }
            warnings += page.sheet.warnings.map { "第 \(page.pageNumber) 页：\($0)" }
        }
        inherit(&records, warnings: &warnings)
        repair(&records, warnings: &warnings)
        // The identity-only check must not change which Scene/Shot/Take the
        // standard transcription and its existing inheritance/repair produced.
        for (index, reel) in bindings { records[index] = binding(records[index], to: reel) }
        validate(records, accuracy: accuracy, warnings: &warnings)
        return RecognitionNormalizer.format(.init(sheetTitle: title, records: records, warnings: warnings), formats: formats)
    }

    public static func mergeHighAccuracy(_ primary: RecognitionSheet, _ audit: RecognitionSheet) -> HighAccuracyMerge {
        let primary = reconcileDuplicates(primary)
        let audit = reconcileDuplicates(audit)
        var records: [RecognitionRecord] = []
        var byKey: [String: Int] = [:]
        var warnings = primary.warnings.map { "主识别：\($0)" } + audit.warnings.map { "核心查漏：\($0)" }
        for record in primary.records {
            guard let key = RecognitionNormalizer.materialKey(record) else {
                records.append(record); warnings.append("主识别返回了一条缺少有效卷号或视频码的记录，请人工核对。"); continue
            }
            guard byKey[key] == nil else { warnings.append("主识别重复返回 \(key)，已保留第一条。"); continue }
            byKey[key] = records.count; records.append(record)
        }
        var conflicts: [Conflict] = [], auditOnly: [String] = []
        for auditRecord in audit.records {
            guard let key = RecognitionNormalizer.materialKey(auditRecord) else {
                warnings.append("核心查漏返回了一条缺少有效卷号或视频码的记录，未自动合并。"); continue
            }
            guard let index = byKey[key] else {
                let candidate = lower(auditRecord)
                byKey[key] = records.count; records.append(candidate); auditOnly.append(key)
                warnings.append("\(key) 仅由核心查漏识别到，已暂列查漏候选并等待最终定向确认。")
                continue
            }
            var primaryRecord = records[index], fields: [String] = []
            for field in ["scene", "shot", "take", "takeStatus"] {
                let left = core(primaryRecord, field), right = core(auditRecord, field)
                if left == nil, right != nil { primaryRecord = setting(primaryRecord, field, value: right); primaryRecord = lower(primaryRecord) }
                else if left != nil, right != nil, left != right { fields.append(field) }
            }
            records[index] = primaryRecord
            if !fields.isEmpty { conflicts.append(.init(key: key, fields: fields, primary: primaryRecord, audit: auditRecord)) }
        }
        // Disagreement inside either pass is as important as disagreement
        // between passes. It must request a third reading, never first-wins.
        let auditByKey = Dictionary(uniqueKeysWithValues: audit.records.compactMap { record in
            RecognitionNormalizer.materialKey(record).map { ($0, record) }
        })
        var requiredByKey: [String: Set<String>] = [:]
        for record in primary.records + audit.records {
            guard let key = RecognitionNormalizer.materialKey(record), let required = record.reviewRequiredFields else { continue }
            requiredByKey[key, default: []].formUnion(required)
        }
        let auditOnlySet = Set(auditOnly)
        // Keep conflict lookup indexed when a page contains many duplicate
        // disagreements; each reconciled pass already has unique material keys.
        var conflictIndexes = Dictionary(uniqueKeysWithValues: conflicts.enumerated().map { ($0.element.key, $0.offset) })
        for record in records {
            guard let key = RecognitionNormalizer.materialKey(record), !auditOnlySet.contains(key) else { continue }
            let fields = (requiredByKey[key] ?? []).filter { ["scene", "shot", "take", "takeStatus"].contains($0) }.sorted()
            guard !fields.isEmpty else { continue }
            if let index = conflictIndexes[key] {
                let previous = conflicts[index]
                conflicts[index] = .init(key: key, fields: Array(Set(previous.fields + fields)).sorted(), primary: previous.primary, audit: previous.audit)
            } else {
                conflictIndexes[key] = conflicts.count
                conflicts.append(.init(key: key, fields: fields, primary: record, audit: auditByKey[key] ?? record))
            }
        }
        // Old compareMaterialRecords sorted missing keys last and, being a
        // modern-JS sort, kept input order for equal (missing) keys.
        // Compute normalization once per record, not inside every comparison.
        let keyed: [(offset: Int, record: RecognitionRecord, key: String)] = records.enumerated().map {
            (offset: $0.offset, record: $0.element, key: RecognitionNormalizer.materialKey($0.element) ?? "~")
        }
        let sorted = keyed.sorted { left, right in
            left.key != right.key ? left.key < right.key : left.offset < right.offset
        }
        records = sorted.map { $0.record }
        return .init(result: .init(sheetTitle: primary.sheetTitle ?? audit.sheetTitle, records: records, warnings: warnings), conflicts: conflicts, auditOnlyKeys: auditOnly)
    }

    public static func applyReview(_ merge: HighAccuracyMerge, review: RecognitionSheet) -> RecognitionSheet {
        var records = merge.result.records
        var warnings = merge.result.warnings + review.warnings.map { "冲突复核：\($0)" }
        // The review response is untrusted third-pass JSON: build the map in
        // input order, keep the first record per key, and warn instead of
        // trapping on duplicates or dropping keyless records silently (same
        // tolerance as mergeHighAccuracy's primary pass).
        var reviewed: [String: RecognitionRecord] = [:]
        let checkedReview = reconcileDuplicates(review)
        warnings += checkedReview.warnings.filter { !review.warnings.contains($0) }.map { "冲突复核：\($0)" }
        for record in checkedReview.records {
            guard let key = RecognitionNormalizer.materialKey(record) else {
                warnings.append("冲突复核返回了一条缺少有效卷号或视频码的记录，已忽略。"); continue
            }
            guard reviewed[key] == nil else { warnings.append("冲突复核重复返回 \(key)，已保留第一条。"); continue }
            reviewed[key] = record
        }
        for conflict in merge.conflicts {
            guard let index = records.firstIndex(where: { RecognitionNormalizer.materialKey($0) == conflict.key }) else { continue }
            var record = records[index], unresolved: [String] = []
            for field in conflict.fields {
                if let value = reviewed[conflict.key].flatMap({ core($0, field) }) { record = setting(record, field, value: value) }
                else { record = setting(record, field, value: nil); unresolved.append(field) }
            }
            record = copy(record, reviewRequired: (record.reviewRequiredFields ?? []).filter { !conflict.fields.contains($0) })
            // A failed third reading leaves the actual competing readings
            // available for manual review. A successful one retires them.
            if conflict.fields.contains("take") {
                var values = Set<String>()
                for reading in [conflict.primary, conflict.audit, reviewed[conflict.key]].compactMap({ $0 }) {
                    values.formUnion(reading.takeCandidates ?? [])
                    if let take = reading.take { values.insert(take) }
                }
                record = copy(record, takeCandidates: .some(unresolved.contains("take") && values.count > 1 ? values.sorted() : nil))
            }
            record = lower(record, fields: unresolved)
            records[index] = record
            warnings.append(unresolved.isEmpty ? "\(conflict.key) 的识别冲突已采用第三次定向复核结果。" : "\(conflict.key) 的冲突字段最终仍无法确认，已留空，请人工核对。")
        }
        for key in merge.auditOnlyKeys {
            guard let index = records.firstIndex(where: { RecognitionNormalizer.materialKey($0) == key }) else { continue }
            guard let checked = reviewed[key] else { records.remove(at: index); warnings.append("\(key) 仅在核心查漏中出现，但最终定向复核未确认，已从结果移除。"); continue }
            var record = records[index]
            // Existence confirmation does not confirm missing/contradictory
            // fields. Keep third-pass unknowns blank instead of reviving audit guesses.
            let fields = ["scene", "shot", "take", "takeStatus"]
            for field in fields { record = setting(record, field, value: core(checked, field)) }
            record = copy(record, reviewRequired: checked.reviewRequiredFields, takeCandidates: .some(checked.takeCandidates))
            records[index] = lower(record, fields: fields.filter { core(checked, $0) == nil })
            warnings.append("\(key) 已由最终定向复核确认存在，保留为查漏补回记录，请人工复核场/镜/次。")
        }
        return .init(sheetTitle: merge.result.sheetTitle, records: records, warnings: warnings)
    }

    /// Preserve the first record's identity/non-core content, but collect every
    /// contradictory core value before allowing a duplicate key to collapse.
    private static func reconcileDuplicates(_ sheet: RecognitionSheet) -> RecognitionSheet {
        var records: [RecognitionRecord] = [], indexes: [String: Int] = [:], warnings = sheet.warnings
        for record in sheet.records {
            guard let key = RecognitionNormalizer.materialKey(record) else { records.append(record); continue }
            guard let index = indexes[key] else { indexes[key] = records.count; records.append(record); continue }
            var first = records[index]
            var conflicts = Set(first.reviewRequiredFields ?? [])
            for field in ["scene", "shot", "take", "takeStatus"] {
                let left = core(first, field), right = core(record, field)
                if let left, let right, left != right { conflicts.insert(field) }
                if left == nil, !conflicts.contains(field) { first = setting(first, field, value: right) }
            }
            if conflicts.contains("take") {
                let values = Set((first.takeCandidates ?? []) + (record.takeCandidates ?? []) + [first.take, record.take].compactMap { $0 })
                first = copy(first, takeCandidates: values.sorted())
            }
            for field in conflicts { first = setting(first, field, value: nil) }
            records[index] = lower(first, fields: Array(conflicts))
            warnings.append(conflicts.isEmpty ? "重复返回 \(key)，已保留第一条。" : "重复返回 \(key) 且字段互相冲突，冲突字段已留空并要求复核。")
        }
        return .init(sheetTitle: sheet.sheetTitle, records: records, warnings: warnings)
    }

    private static func inherit(_ records: inout [RecognitionRecord], warnings: inout [String]) {
        // Frozen old inheritSceneAndShot ordering (lib/ai-client.mjs): page,
        // normalized reel (never zero-padded), clip ordinal with missing last,
        // and the source index as the final tie-breaker so equal keys keep
        // input order deterministically.
        // Decorate once so comparison does no repeated regex/string parsing.
        let keys = records.map {
            (page: $0.sourcePage ?? 0, reel: RecognitionNormalizer.normalizeCard($0.cardNumber) ?? "~",
             ordinal: RecognitionNormalizer.videoOrdinal($0.videoCode) ?? Int.max)
        }
        let order = records.indices.sorted {
            let left = keys[$0], right = keys[$1]
            if left.page != right.page { return left.page < right.page }
            if left.reel != right.reel { return left.reel < right.reel }
            if left.ordinal != right.ordinal { return left.ordinal < right.ordinal }
            return $0 < $1
        }
        var last: [String: (String?, String?)] = [:]
        for index in order {
            guard let reel = RecognitionNormalizer.normalizeCard(records[index].cardNumber) else { continue }
            let old = records[index], previous = last[reel], reviewed = Set(old.reviewRequiredFields ?? [])
            let scene = old.scene ?? (reviewed.contains("scene") ? nil : previous?.0)
            let shot = old.shot ?? (reviewed.contains("shot") || (old.scene != nil && old.scene != previous?.0) ? nil : previous?.1)
            let inherited = [old.scene == nil && scene != nil ? "场次" : nil, old.shot == nil && shot != nil ? "镜" : nil].compactMap { $0 }
            records[index] = copy(old, scene: scene, shot: shot)
            if !inherited.isEmpty { warnings.append("第 \(old.sourcePage ?? 0) 页 \(reel) \(old.videoCode ?? "未知条号") 的\(inherited.joined(separator: "、"))已按同卷条号顺序的上一条记录继承。") }
            last[reel] = (scene, shot)
        }
    }

    private static func repair(_ records: inout [RecognitionRecord], warnings: inout [String]) {
        var groups: [String: [Int]] = [:]
        for index in records.indices { if let reel = RecognitionNormalizer.normalizeCard(records[index].cardNumber), RecognitionNormalizer.videoOrdinal(records[index].videoCode) != nil { groups[reel, default: []].append(index) } }
        for (reel, indexes) in groups {
            // Old reconcileRecordSequences ended its clip sort with the source
            // index so duplicate ordinals keep input order.
            let sorted = indexes.sorted {
                let lo = RecognitionNormalizer.videoOrdinal(records[$0].videoCode)!, ro = RecognitionNormalizer.videoOrdinal(records[$1].videoCode)!
                return lo != ro ? lo < ro : $0 < $1
            }
            if sorted.count >= 3 {
                for position in 1..<(sorted.count - 1) {
                    let a = records[sorted[position - 1]], b = records[sorted[position]], c = records[sorted[position + 1]]
                    guard RecognitionNormalizer.videoOrdinal(b.videoCode) == RecognitionNormalizer.videoOrdinal(a.videoCode)! + 1,
                          RecognitionNormalizer.videoOrdinal(c.videoCode) == RecognitionNormalizer.videoOrdinal(b.videoCode)! + 1,
                          a.scene != nil, a.scene == b.scene, b.scene == c.scene, a.shot != nil, a.shot == c.shot,
                          let firstTake = Int(a.take ?? ""), Int(c.take ?? "") == firstTake + 2,
                          ResolveCSVNormalization.compoundTake(b.take) == nil,
                          !(b.reviewRequiredFields ?? []).contains(where: { ["shot", "take"].contains($0) }) else { continue }
                    let expected = String(format: "%02d", firstTake + 1)
                    if b.shot != a.shot || b.take != expected {
                        let oldValue = "\(b.shot ?? "空")/\(b.take ?? "空")"
                        records[sorted[position]] = lower(copy(b, scene: b.scene, shot: a.shot, take: expected), fields: ["shot", "take"])
                        warnings.append("第 \(b.sourcePage ?? 0) 页 \(reel) \(b.videoCode ?? "未知条号") 位于连续条号与同镜次序之间，已将镜/次从 \(oldValue) 校正为 \(a.shot!)/\(expected)，请人工复核。")
                    }
                }
            }
            repairDroppedShotTens(&records, indexes: sorted, reel: reel, warnings: &warnings)
        }
    }

    /// Repairs a stable multi-row run such as shot 17 followed by 08/01,
    /// 08/02. Requiring two rows prevents a lone ambiguous digit from being
    /// promoted into an unverified two-digit shot number.
    private static func repairDroppedShotTens(_ records: inout [RecognitionRecord], indexes: [Int], reel: String, warnings: inout [String]) {
        var position = 1
        while position < indexes.count {
            let previous = records[indexes[position - 1]], current = records[indexes[position]]
            guard RecognitionNormalizer.videoOrdinal(current.videoCode) == RecognitionNormalizer.videoOrdinal(previous.videoCode)! + 1,
                  current.scene != nil, current.scene == previous.scene,
                  Int(current.take ?? "") == 1,
                  !(current.reviewRequiredFields ?? []).contains(where: { ["shot", "take"].contains($0) }),
                  let previousShot = Int(previous.shot ?? ""), let currentShot = Int(current.shot ?? "") else {
                position += 1; continue
            }
            let expectedShot = previousShot + 1
            guard currentShot < 10, (10..<100).contains(expectedShot), expectedShot % 10 == currentShot else {
                position += 1; continue
            }
            var run = [position], expectedTake = 2, cursor = position + 1
            while cursor < indexes.count {
                let candidate = records[indexes[cursor]], preceding = records[indexes[cursor - 1]]
                guard RecognitionNormalizer.videoOrdinal(candidate.videoCode) == RecognitionNormalizer.videoOrdinal(preceding.videoCode)! + 1,
                      candidate.scene == current.scene,
                      !(candidate.reviewRequiredFields ?? []).contains(where: { ["shot", "take"].contains($0) }),
                      Int(candidate.shot ?? "") == currentShot, Int(candidate.take ?? "") == expectedTake else { break }
                run.append(cursor); expectedTake += 1; cursor += 1
            }
            guard run.count >= 2 else { position += 1; continue }
            let corrected = String(format: "%02d", expectedShot), recognized = current.shot ?? "空"
            for runPosition in run {
                let index = indexes[runPosition]
                records[index] = lower(copy(records[index], shot: corrected), fields: ["shot"])
            }
            let first = records[indexes[run[0]]], last = records[indexes[run[run.count - 1]]]
            warnings.append("第 \(current.sourcePage ?? 0) 页 \(reel) \(first.videoCode ?? "未知条号")–\(last.videoCode ?? "未知条号") 的镜号连续从 \(previous.shot ?? "空") 进入下一组，已将疑似漏写十位的 \(recognized) 校正为 \(corrected)，请人工复核。")
            position += run.count
        }
    }

    private static func validate(_ records: [RecognitionRecord], accuracy: ProjectSettings.AccuracyMode, warnings: inout [String]) {
        // The recognition stage reports through the shared detector so its
        // warnings carry the exact frozen messages the CSV export produces,
        // and the stable `type:key` identity lets downstream stages dedupe.
        let anomalies = (try? SequenceAnomalyDetector.detect(records.map(SequenceAnomalyDetector.Input.init))) ?? []
        warnings += anomalies.map(\.message)
        if !anomalies.isEmpty && accuracy != .high { warnings.append("快速模式仅执行单次识别，以上 \(anomalies.count) 条序列异常未经过双重校验，建议使用精确模式重新识别。") }
    }

    private static func core(_ record: RecognitionRecord, _ field: String) -> String? {
        switch field { case "scene": return record.scene; case "shot": return record.shot; case "take": return record.take; case "takeStatus": return record.takeStatus?.rawValue; default: return nil }
    }
    private static func setting(_ record: RecognitionRecord, _ field: String, value: String?) -> RecognitionRecord {
        copy(record, scene: field == "scene" ? value : record.scene, shot: field == "shot" ? value : record.shot, take: field == "take" ? value : record.take, status: field == "takeStatus" ? LegacyTakeStatusAdapter.status(from: value) : record.takeStatus)
    }
    private static func lower(_ record: RecognitionRecord, fields: [String] = []) -> RecognitionRecord {
        let required = Array(Set((record.reviewRequiredFields ?? []) + fields)).sorted()
        return copy(record, confidence: record.confidence == .high ? .medium : record.confidence, reviewRequired: required.isEmpty ? nil : required)
    }
    static func binding(_ record: RecognitionRecord, to reel: String?) -> RecognitionRecord {
        var fields = record.reviewRequiredFields ?? []
        fields.removeAll { $0 == "cardNumber" }
        if reel == nil { fields.append("cardNumber") }
        // A combined clip name could otherwise recreate an unverified reel
        // at the CSV boundary. A plain clip ordinal is safe to keep for review.
        let video = reel == nil && record.videoCode?.wholeMatch(of: /C[0-9]{3}/) == nil ? nil : record.videoCode
        return copy(record, card: .some(reel), video: .some(video),
                    reviewRequired: .some(fields.isEmpty ? nil : fields))
    }

    private static func copy(_ r: RecognitionRecord, id: String? = nil, sourcePage: Int? = nil, card: String?? = nil, video: String?? = nil, scene: String?? = nil, shot: String?? = nil, take: String?? = nil, status: TakeStatus?? = nil, confidence: RecognitionConfidence? = nil, reviewRequired: [String]?? = nil, takeCandidates: [String]?? = nil) -> RecognitionRecord {
        .init(id: id ?? r.id, sourcePage: sourcePage ?? r.sourcePage, cardNumber: card ?? r.cardNumber, videoCode: video ?? r.videoCode,
              scene: scene ?? r.scene, shot: shot ?? r.shot, take: take ?? r.take, takeStatus: status ?? r.takeStatus,
              description: r.description, comments: r.comments, shotSize: r.shotSize, cameraPosition: r.cameraPosition,
              confidence: confidence ?? r.confidence, reviewRequiredFields: reviewRequired ?? r.reviewRequiredFields, takeCandidates: takeCandidates ?? r.takeCandidates)
    }
}
