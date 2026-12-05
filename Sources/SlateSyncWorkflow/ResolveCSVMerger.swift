import Foundation
import SlateSyncDomain

/// Indexed Resolve merge service. All mutation is confined to local value
/// copies so cancellation or validation failure cannot publish a partial table.
public actor ResolveCSVMerger {
    private struct MetadataValue {
        var sensorFPS = ""
        var shootDay = ""
    }

    private struct Candidate {
        let recordIndex: Int
        let key: String
        let fileName: String
        let scene: String
        let shot: String
        let take: String
        let comments: String
        let status: String
        let missing: [String]
        let reviewFields: [String]
    }

    public init() {}

    public func merge(
        source: ResolveCSVTable,
        records: [ResolveSlateRecord],
        metadata: [PersistedSlateMetadata] = [],
        fieldFormats: ResolveFieldFormats = .init(),
        comments: ResolveComments = .init(),
        edits: [ResolveSparseEdit] = [],
        knownAnomalyKeys: Set<String> = [],
        preserveTemplate: Bool = false
    ) throws -> ResolveMergeResult {
        try fieldFormats.validate()
        try comments.validate()
        var headers = source.headers
        guard !headers.isEmpty else { throw SlateSyncError(code: "CSV_EMPTY", message: "尚未载入有效的 Resolve CSV") }
        var rows = source.rows.map { Self.normalizedRow($0, width: headers.count) }
        var columns = try ResolveHeaders.resolve(headers)
        guard ResolveHeaders.hasIdentifier(columns) else { throw SlateSyncError(code: "CSV_COLUMNS", message: "CSV 缺少素材标识列") }
        var warnings: [String] = []
        var addedColumns: [String] = []
        let baseKeys = records.map(Self.recordKey)
        let hasMetadata = !metadata.isEmpty || records.indices.contains {
            !baseKeys[$0].isEmpty && (records[$0].cameraFps != nil || records[$0].shootDay != nil)
        }
        let required: [(WritableKeyPath<ResolveColumnIndexes, Int>, String)] = !hasMetadata
            ? [(\.shot, "Shot"), (\.scene, "Scene"), (\.take, "Take"), (\.comments, "Comments")]
            : [(\.shot, "Shot"), (\.scene, "Scene"), (\.take, "Take"), (\.comments, "Comments"), (\.cameraFPS, "Camera FPS"), (\.shootDay, "Shoot Day")]
        for (path, header) in required where columns[keyPath: path] < 0 {
            // The desktop worksheet writes into the imported Resolve template.
            // Other workflow callers retain the established column-creation policy.
            if preserveTemplate {
                warnings.append("原 CSV 缺少 \(header) 列，已跳过此字段。")
                continue
            }
            headers.append(header)
            rows.indices.forEach { rows[$0].append("") }
            addedColumns.append(header)
            warnings.append("原 CSV 缺少 \(header) 列，已按 Resolve 字段名添加。")
            columns = try ResolveHeaders.resolve(headers)
        }

        var changes: [ResolveCSVChange] = []
        var updatedRows = Set<Int>()
        // Identity edits must participate in the same matching used by the
        // scanner. Other cell overrides still apply after automatic backfill.
        let identityColumns = columns.identityColumns.subtracting([columns.shootDay, columns.cameraFPS])
        for edit in edits where identityColumns.contains(edit.columnIndex) {
            guard rows.indices.contains(edit.rowIndex), headers.indices.contains(edit.columnIndex) else { continue }
            Self.applySparseEdit(edit.value, column: edit.columnIndex, row: edit.rowIndex, headers: headers, rows: &rows, changes: &changes, updatedRows: &updatedRows)
        }
        var rowIndex = Self.buildRowIndex(rows, columns: columns, warnings: &warnings)
        var rowKeys = Array(repeating: "", count: rows.count)
        for (key, numbers) in rowIndex { for number in numbers { rowKeys[number] = key } }
        // Roll/clip numbers can repeat across shooting days. A duplicate key is
        // safe for fan-out only if the source rows do not contradict one another.
        let disambiguators = columns.filePath + columns.clipDirectory + columns.startTC + [columns.shootDay].filter { $0 >= 0 }
        func conflicts(_ indexes: [Int]) -> Bool {
            guard indexes.count > 1 else { return false }
            for column in columns.fileName {
                let paths = Set(indexes.compactMap { index -> String? in
                    let name = rows[index][column]
                    guard name.contains("/") || name.contains("\\") else { return nil }
                    return (name.replacingOccurrences(of: "\\", with: "/") as NSString).deletingLastPathComponent
                })
                if paths.count > 1 { return true }
                // Camera exports can omit every locator except the basename,
                // e.g. H001C0001_260812_… and H001C0001_260826_….
                // Ordinary copy/proxy suffixes are not evidence of another day.
                let dates = Set(indexes.compactMap { Self.cameraFilenameDay(rows[$0][column]) })
                if dates.count > 1 { return true }
            }
            for column in disambiguators {
                let values = Set(indexes.map { ResolveCSVNormalization.clean(rows[$0][column]) }.filter { !$0.isEmpty })
                if values.count > 1 { return true }
            }
            return false
        }
        var ambiguousKeys = Set(rowIndex.keys.filter { conflicts(rowIndex[$0] ?? []) })
        // Explicit names/paths are used only for records without a usable
        // camera key, or a full path deliberately assigned by the operator.
        let namedKeys = Set(baseKeys.filter { $0.hasPrefix("file:") })
        if !namedKeys.isEmpty {
            let identityFields = columns.filePath + columns.fileName + columns.clipName
            for (index, row) in rows.enumerated() {
                var names = Set(identityFields.map { "file:" + Self.matchName(row[$0]) }).intersection(namedKeys)
                // Resolve also exports a directory and basename in separate
                // columns. The same explicit path must select the same clip.
                for directory in columns.clipDirectory where !row[directory].isEmpty {
                    let root = Self.matchName(row[directory])
                    for file in columns.fileName where !row[file].isEmpty {
                        let path = "file:" + (root as NSString).appendingPathComponent(Self.matchName(row[file]))
                        if namedKeys.contains(path) { names.insert(path) }
                    }
                }
                guard names.count == 1, let name = names.first else { continue }
                if !rowKeys[index].isEmpty {
                    let old = rowKeys[index]
                    rowIndex[old]?.removeAll { $0 == index }
                    if rowIndex[old]?.isEmpty == true { rowIndex.removeValue(forKey: old) }
                }
                rowKeys[index] = name
                rowIndex[name, default: []].append(index)
            }
            // A manual assignment must never make the remaining generic camera
            // key appear safe by elimination. Keep the original collisions.
            for name in namedKeys where conflicts(rowIndex[name] ?? []) { ambiguousKeys.insert(name) }
        }
        // Bind a human choice against the original identities before sidecars
        // or slate values change the worksheet. An old decision that no longer
        // identifies one row remains pending, even if only one other clip is left.
        var keys = baseKeys
        let selectedKeys = records.indices.compactMap { records[$0].sourceSelection == nil ? nil : baseKeys[$0] }
        var options: [String: [ResolveSourceOption]] = [:]
        for key in ambiguousKeys.union(selectedKeys) {
            let indexes = rowIndex[key] ?? []
            let identities = indexes.map { Self.sourceIdentity(rows[$0], columns: columns) }
            let counts = identities.reduce(into: [ResolveSourceIdentity: Int]()) { $0[$1, default: 0] += 1 }
            options[key] = zip(indexes, identities).map { .init(row: $0, identity: $1, selectable: counts[$1] == 1) }
        }
        for (index, record) in records.enumerated() {
            guard let selection = record.sourceSelection else { continue }
            let key = baseKeys[index]
            guard let choices = options[key],
                  let chosen = choices.first(where: { $0.selectable && $0.identity == selection }) else {
                keys[index] = ""
                continue
            }
            guard choices.count > 1 || ambiguousKeys.contains(key) else { continue }
            let selectedKey = "selected:" + String(chosen.row)
            keys[index] = selectedKey
            if rowKeys[chosen.row] != selectedKey {
                rowIndex[key]?.removeAll { $0 == chosen.row }
                if rowIndex[key]?.isEmpty == true { rowIndex.removeValue(forKey: key) }
                rowKeys[chosen.row] = selectedKey
                rowIndex[selectedKey] = [chosen.row]
            }
            ambiguousKeys.insert(key)
        }
        var localMetadata = metadata
        for (index, record) in records.enumerated() where !keys[index].isEmpty && (record.cameraFps != nil || record.shootDay != nil) {
            localMetadata.append(.init(materialKey: keys[index], sensorFps: record.cameraFps, shootDay: record.shootDay))
        }
        // Preserve the established order of source metadata and identity diagnostics.
        var metadataWarnings: [String] = []
        let metadataIndex = Self.buildMetadataIndex(localMetadata, warnings: &metadataWarnings)
        warnings.insert(contentsOf: metadataWarnings, at: 0)
        var recognizedKeys = Set<String>()
        var recognizedKeyOrder: [String] = []
        for key in keys {
            if !key.isEmpty, recognizedKeys.insert(key).inserted { recognizedKeyOrder.append(key) }
        }
        var fpsRows = Set<Int>()
        var dayRows = Set<Int>()
        var fpsMaterials = 0
        var dayMaterials = 0
        var missingFPSKeys = Set<String>()
        var missingDayKeys = Set<String>()

        // Sidecar fields depend only on material identity and remain independent
        // from incomplete/conflicting Scene, Shot and Take recognition.
        for key in recognizedKeyOrder {
            try Task.checkCancellation()
            guard let matchedRows = rowIndex[key], !matchedRows.isEmpty else { continue }
            guard !ambiguousKeys.contains(key) else { continue }
            let sidecar = metadataIndex[key]
            if columns.cameraFPS >= 0, let sidecar, !sidecar.sensorFPS.isEmpty {
                fpsMaterials += 1
                for rowNumber in matchedRows {
                    fpsRows.insert(rowNumber)
                    let previous = ResolveCSVNormalization.clean(rows[rowNumber][columns.cameraFPS])
                    Self.write(sidecar.sensorFPS, field: "cameraFps", column: columns.cameraFPS, row: rowNumber, headers: headers, rows: &rows, changes: &changes, updatedRows: &updatedRows)
                    if !previous.isEmpty, previous != sidecar.sensorFPS {
                        let fileName = Self.rowDisplayName(rows[rowNumber], columns: columns)
                        warnings.append("CSV 第 \(rowNumber + 2) 行 \(fileName.isEmpty ? ResolveCSVNormalization.canonicalKeyToMaterialPrefix(key) : fileName) 已覆盖：\(headers[columns.cameraFPS])“\(previous)”→“\(sidecar.sensorFPS)”。")
                    }
                }
            } else if columns.cameraFPS >= 0, !localMetadata.isEmpty { missingFPSKeys.insert(key) }
            if columns.shootDay >= 0, let sidecar, !sidecar.shootDay.isEmpty {
                dayMaterials += 1
                for rowNumber in matchedRows {
                    dayRows.insert(rowNumber)
                    let previous = ResolveCSVNormalization.clean(rows[rowNumber][columns.shootDay])
                    Self.write(sidecar.shootDay, field: "shootDay", column: columns.shootDay, row: rowNumber, headers: headers, rows: &rows, changes: &changes, updatedRows: &updatedRows)
                    if !previous.isEmpty, previous != sidecar.shootDay {
                        let fileName = Self.rowDisplayName(rows[rowNumber], columns: columns)
                        warnings.append("CSV 第 \(rowNumber + 2) 行 \(fileName.isEmpty ? ResolveCSVNormalization.canonicalKeyToMaterialPrefix(key) : fileName) 已覆盖：\(headers[columns.shootDay])“\(previous)”→“\(sidecar.shootDay)”。")
                    }
                }
            } else if columns.shootDay >= 0, !localMetadata.isEmpty { missingDayKeys.insert(key) }
        }

        let unrecognizedKeys = rowIndex.keys.filter { !recognizedKeys.contains($0) }.sorted(by: ResolveCSVNormalization.compareMaterialKeys)
        let unrecognizedMaterials = unrecognizedKeys.map(ResolveCSVNormalization.canonicalKeyToMaterialPrefix)
        let unrecognizedRows = unrecognizedKeys.flatMap { rowIndex[$0] ?? [] }
        if !unrecognizedMaterials.isEmpty {
            warnings.append("完整性对账：Resolve CSV 中有 \(unrecognizedMaterials.count) 个素材未在场记识别结果中出现（\(ResolveCSVNormalization.compactMaterialRanges(unrecognizedKeys))）。这些行不会自动回填，请检查是否漏页或漏识别。")
        }
        var statuses = Array<ResolveRecordStatus?>(repeating: nil, count: records.count)
        var candidates: [Candidate] = []

        for (index, record) in records.enumerated() {
            if index.isMultiple(of: 256) { try Task.checkCancellation() }
            let key = keys[index]
            let baseKey = baseKeys[index]
            let fileName = baseKey.hasPrefix("file:") ? String(baseKey.dropFirst(5)) : ResolveCSVNormalization.materialPrefix(cardNumber: record.cardNumber, videoCode: record.videoCode)
            // Resolve identity before comparing Take values: records on two
            // different shooting days can legitimately have different Takes.
            if ambiguousKeys.contains(key) || (key.isEmpty && record.sourceSelection != nil) {
                let choices = options[baseKey] ?? []
                statuses[index] = .init(recordIndex: index, status: "conflict", fileName: fileName,
                    rowIndexes: choices.map(\.row), sourceOptions: choices)
                if let fileName { warnings.append("\(fileName) 对应多个来源、时码或拍摄日，已停止自动回填。请在对应素材行人工填写。") }
                continue
            }
            guard !key.isEmpty, let fileName else {
                statuses[index] = ResolveRecordStatus(recordIndex: index, status: "missing-key")
                warnings.append("第 \(index + 1) 条缺少卷号、视频码不是 C0XX 格式，或卷号与视频码内的素材标识冲突，不会写入 CSV。")
                continue
            }
            let scene = ResolveCSVNormalization.normalizeScene(record.scene, format: fieldFormats.scene)
            let shot = ResolveCSVNormalization.normalizeShot(record.shot, format: fieldFormats.shot)
            let take = ResolveCSVNormalization.normalizeTake(record.take, format: fieldFormats.take)
            let missing = [(scene, "场次"), (shot, "镜"), (take, "次")].filter { $0.0.isEmpty }.map(\.1)
            let comment = record.takeStatus == .rejected ? "NG" : ResolveCSVNormalization.comment(for: record.takeStatus, legacyGoodTake: record.goodTake, comments: comments)
            let status = record.takeStatus?.rawValue ?? (record.goodTake == true ? TakeStatus.passed.rawValue : record.goodTake == false ? TakeStatus.hold.rawValue : "")
            candidates.append(Candidate(recordIndex: index, key: key, fileName: fileName, scene: scene, shot: shot, take: take, comments: comment, status: status, missing: missing,
                reviewFields: record.reviewRequiredFields.filter { ["scene", "shot", "take", "takeStatus"].contains($0) }))
        }

        let groups = Dictionary(grouping: candidates, by: \.key)
        var groupOrder: [String] = []
        var seenGroupKeys = Set<String>()
        for candidate in candidates where seenGroupKeys.insert(candidate.key).inserted { groupOrder.append(candidate.key) }
        var matchedRecordCount = 0
        for key in groupOrder {
            try Task.checkCancellation()
            guard let group = groups[key], let first = group.first else { continue }
            // A partial row can still contradict a complete row. Inspect all
            // available evidence before choosing any exportable candidate.
            let takeValues = Set(group.flatMap { candidate in
                (records[candidate.recordIndex].takeCandidates ?? []).map { ResolveCSVNormalization.normalizeTake($0, format: fieldFormats.take) } + [candidate.take]
            }.filter { !$0.isEmpty })
            let otherConflict = [\Candidate.scene, \.shot].contains { field in
                Set(group.map { $0[keyPath: field] }.filter { !$0.isEmpty }).count > 1
            } || Set(group.map(\.status)).count > 1
            guard !otherConflict, takeValues.count <= 1 else {
                // Confirming the Take alone must leave independent Shot or
                // status disagreements visible on the following merge.
                let takeConflict = takeValues.count > 1
                    ? ResolveTakeConflict(records: group.map(\.recordIndex), values: takeValues.sorted()) : nil
                for candidate in group {
                    statuses[candidate.recordIndex] = .init(recordIndex: candidate.recordIndex, status: "conflict",
                        fileName: candidate.fileName, rowIndexes: rowIndex[key], takeConflict: takeConflict)
                }
                warnings.append("\(first.fileName) 在识别结果中出现了互相冲突的场、镜、次或条次状态，这些场记字段已停止写入，请人工校对；有效的 Camera FPS 和 Shoot Day 仍会独立回填。")
                continue
            }
            for candidate in group where !candidate.missing.isEmpty {
                statuses[candidate.recordIndex] = ResolveRecordStatus(recordIndex: candidate.recordIndex, status: "incomplete", fileName: candidate.fileName, missingFields: candidate.missing)
                warnings.append("第 \(candidate.recordIndex + 1) 条 \(candidate.fileName) 缺少\(candidate.missing.joined(separator: "、"))，Scene、Shot、Take 和 Comments 不会写入；有效的 Camera FPS 和 Shoot Day 仍会独立回填。")
            }
            let complete = group.filter { $0.missing.isEmpty }
            guard let primary = complete.first else { continue }
            for duplicate in complete.dropFirst() { statuses[duplicate.recordIndex] = ResolveRecordStatus(recordIndex: duplicate.recordIndex, status: "duplicate", fileName: duplicate.fileName) }
            guard let matchedRows = rowIndex[key], !matchedRows.isEmpty else {
                statuses[primary.recordIndex] = ResolveRecordStatus(recordIndex: primary.recordIndex, status: "unmatched", fileName: primary.fileName)
                warnings.append("\(primary.fileName) 未在 Resolve CSV 的卷名或文件名中找到，不会新增虚构素材行。")
                continue
            }
            var fileNames: [String] = []
            for rowNumber in matchedRows {
                let changeStart = changes.count
                Self.write(primary.scene, field: "scene", column: columns.scene, row: rowNumber, headers: headers, rows: &rows, changes: &changes, updatedRows: &updatedRows)
                Self.write(primary.shot, field: "shot", column: columns.shot, row: rowNumber, headers: headers, rows: &rows, changes: &changes, updatedRows: &updatedRows)
                Self.write(primary.take, field: "take", column: columns.take, row: rowNumber, headers: headers, rows: &rows, changes: &changes, updatedRows: &updatedRows)
                if columns.comments >= 0 {
                    let existing = rows[rowNumber][columns.comments]
                    var note = existing
                    // A recognized status can replace a status-only cell. Keep
                    // production notes verbatim and append new information once.
                    if !primary.comments.isEmpty, LegacyTakeStatusAdapter.status(fromResolveComment: existing, comments: comments) != nil {
                        note = ""
                    }
                    let freeText = records[primary.recordIndex].comments ?? ""
                    for value in [primary.comments, freeText] where !value.isEmpty && !("\n" + note + "\n").contains("\n" + value + "\n") {
                        note = note.isEmpty ? value : note + "\n" + value
                    }
                    Self.write(note, field: "comments", column: columns.comments, row: rowNumber, headers: headers, rows: &rows, changes: &changes, updatedRows: &updatedRows)
                }
                let displayName = Self.rowDisplayName(rows[rowNumber], columns: columns)
                fileNames.append(displayName.isEmpty ? primary.fileName : displayName)
                let overwritten = changes[changeStart...].filter { !$0.previous.isEmpty }
                if !overwritten.isEmpty {
                    warnings.append("CSV 第 \(rowNumber + 2) 行 \(displayName.isEmpty ? primary.fileName : displayName) 已覆盖：\(overwritten.map { "\($0.header)“\($0.previous)”→“\($0.next)”" }.joined(separator: "，"))。")
                }
            }
            // A match to a template without writable target columns is not
            // an exportable backfill. Count actual row changes only in write().
            if [columns.scene, columns.shot, columns.take, columns.comments].allSatisfy({ $0 < 0 }) && !fpsRows.isSuperset(of: matchedRows) && !dayRows.isSuperset(of: matchedRows) {
                statuses[primary.recordIndex] = .init(recordIndex: primary.recordIndex, status: "missing-columns", fileName: primary.fileName, rowIndexes: matchedRows)
                continue
            }
            matchedRecordCount += 1
            // Automatic repairs stay previewable but must remain visible at
            // the export confirmation boundary until the user reviews them.
            let reviewFields = Array(Set(group.flatMap(\.reviewFields))).sorted()
            statuses[primary.recordIndex] = ResolveRecordStatus(recordIndex: primary.recordIndex, status: reviewFields.isEmpty ? "matched" : "review-required", fileName: fileNames.first ?? primary.fileName, fileNames: fileNames, rowIndexes: matchedRows, matchedRows: matchedRows.count, missingFields: reviewFields.isEmpty ? nil : reviewFields)
            if !reviewFields.isEmpty { warnings.append("\(primary.fileName) 包含自动修正或待复核字段：\(reviewFields.joined(separator: "、"))，导出前请人工校对。") }
        }

        let orderedMissingFPS = missingFPSKeys.sorted(by: ResolveCSVNormalization.compareMaterialKeys)
        let orderedMissingDay = missingDayKeys.sorted(by: ResolveCSVNormalization.compareMaterialKeys)
        if !orderedMissingFPS.isEmpty {
            warnings.append("Sensor FPS 对账：\(orderedMissingFPS.count) 个已识别且匹配 CSV 的素材没有可用 slate.txt（\(ResolveCSVNormalization.compactMaterialRanges(orderedMissingFPS))），其 Camera FPS 保持原值。")
        }
        if !orderedMissingDay.isEmpty {
            warnings.append("Shoot Day 对账：\(orderedMissingDay.count) 个已识别且匹配 CSV 的素材没有可用 Shot Date（\(ResolveCSVNormalization.compactMaterialRanges(orderedMissingDay))），其 Shoot Day 保持原值。")
        }

        // Matched candidates were normalized before writing. Unmatched,
        // conflicting and incomplete rows retain their original cell values;
        // a whole-table cleanup would silently erase unrelated Resolve notes.
        // Preserve request order exactly; a Dictionary here would reintroduce
        // process-randomized audit ordering for multiple manual edits.
        for edit in edits where !identityColumns.contains(edit.columnIndex) {
            guard rows.indices.contains(edit.rowIndex), headers.indices.contains(edit.columnIndex) else { continue }
            Self.applySparseEdit(edit.value, column: edit.columnIndex, row: edit.rowIndex, headers: headers, rows: &rows, changes: &changes, updatedRows: &updatedRows)
        }

        for change in changes where !change.previous.isEmpty && change.next.isEmpty {
            warnings.append("CSV 第 \(change.rowIndex + 2) 行 \(change.header)“\(change.previous)”→“”。")
        }
        return ResolveMergeResult(
            table: ResolveCSVTable(headers: headers, rows: rows, format: source.format),
            statuses: statuses,
            warnings: warnings,
            addedColumns: addedColumns,
            matchedRecordCount: matchedRecordCount,
            cameraFpsMatchedMaterialCount: fpsMaterials,
            cameraFpsMatchedRowCount: fpsRows.count,
            shootDayMatchedMaterialCount: dayMaterials,
            shootDayMatchedRowCount: dayRows.count,
            updatedRowCount: updatedRows.count,
            changes: changes,
            expectedMaterialCount: rowIndex.count,
            recognizedMaterialCount: rowIndex.count - unrecognizedKeys.count,
            unrecognizedMaterials: unrecognizedMaterials,
            unrecognizedRowIndexes: unrecognizedRows,
            rowKeys: rowKeys,
            missingCameraFPSKeys: orderedMissingFPS,
            missingShootDayKeys: orderedMissingDay,
            sequenceAnomalies: try sequenceAnomalies(records, excluding: knownAnomalyKeys)
        )
    }

    public func standaloneTable(records: [ResolveSlateRecord], fieldFormats: ResolveFieldFormats = .init()) throws -> ResolveCSVTable {
        try fieldFormats.validate()
        var rows: [[String]] = []
        for (index, record) in records.enumerated() {
            if index.isMultiple(of: 512) { try Task.checkCancellation() }
            let scene = ResolveCSVNormalization.normalizeScene(record.scene, format: fieldFormats.scene)
            let shot = ResolveCSVNormalization.normalizeShot(record.shot, format: fieldFormats.shot)
            let take = ResolveCSVNormalization.normalizeTake(record.take, format: fieldFormats.take)
            guard !scene.isEmpty, !shot.isEmpty, !take.isEmpty else { continue }
            rows.append([scene, shot, take, record.comments ?? ""])
        }
        return ResolveCSVTable(
            headers: ["Scene", "Shot", "Take", "Comments"],
            rows: rows,
            format: ResolveCSVFormat(encoding: .utf16LittleEndian, bom: true, delimiter: ",", lineEnding: "\r\n", finalNewline: true)
        )
    }

    public func collectMaterialKeys(_ table: ResolveCSVTable, edits: [ResolveSparseEdit] = []) throws -> (keys: [String], warnings: [String]) {
        let columns = try ResolveHeaders.resolve(table.headers)
        var warnings: [String] = []
        var rows = table.rows.map { Self.normalizedRow($0, width: table.headers.count) }
        let identities = columns.identityColumns
        for edit in edits where identities.contains(edit.columnIndex) && rows.indices.contains(edit.rowIndex) && table.headers.indices.contains(edit.columnIndex) {
            rows[edit.rowIndex][edit.columnIndex] = edit.value
        }
        let index = Self.buildRowIndex(rows, columns: columns, warnings: &warnings)
        return (index.keys.sorted(by: ResolveCSVNormalization.compareMaterialKeys), warnings)
    }

    /// Delegates to the shared detector so export and recognition can never
    /// drift apart. `knownAnomalyKeys` carries the stable `type:key` values
    /// already reported at recognition time; those anomalies are excluded
    /// from the export result instead of being shown twice.
    public func sequenceAnomalies(
        _ records: [ResolveSlateRecord],
        excluding knownAnomalyKeys: Set<String> = []
    ) throws -> [SlateSequenceAnomaly] {
        try SequenceAnomalyDetector.detect(records.map(SequenceAnomalyDetector.Input.init), excluding: knownAnomalyKeys)
    }

    private static func cameraFilenameDay(_ name: String) -> String? {
        let filename = (matchName(name) as NSString).lastPathComponent
        let parts = (filename as NSString).deletingPathExtension.split(separator: "_", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count >= 2, [6, 8].contains(parts[1].count),
              parts[1].utf8.allSatisfy({ (48...57).contains($0) }),
              !ResolveCSVNormalization.extractCombinedMaterialKey(String(parts[0])).isEmpty else { return nil }
        let day = ResolveCSVNormalization.normalizeShootDay(String(parts[1]))
        return day.isEmpty ? nil : day
    }

    private static func sourceIdentity(_ row: [String], columns: ResolveColumnIndexes) -> ResolveSourceIdentity {
        func first(_ indexes: [Int]) -> String {
            for index in indexes where !row[index].isEmpty { return matchName(row[index]) }
            return ""
        }
        let file = first(columns.fileName + columns.clipName)
        let directory = first(columns.clipDirectory)
        let fullPath = first(columns.filePath)
        let path = fullPath.isEmpty && !directory.isEmpty ? (directory as NSString).appendingPathComponent(file) : fullPath
        let day = columns.shootDay >= 0 ? ResolveCSVNormalization.clean(row[columns.shootDay]) : ""
        return .init(file: file, path: path, day: day.isEmpty ? cameraFilenameDay(file) ?? "" : day, startTC: first(columns.startTC))
    }

    private static func matchName(_ name: String) -> String {
        let clean = ResolveCSVNormalization.clean(name)
        if clean.hasPrefix("file:"), let url = URL(string: clean), url.isFileURL { return url.path }
        return clean.replacingOccurrences(of: "\\", with: "/")
    }

    private static func recordKey(_ record: ResolveSlateRecord) -> String {
        let canonical = ResolveCSVNormalization.canonicalMaterialKey(cardNumber: record.cardNumber, videoCode: record.videoCode)
        let name = matchName(record.sourceFileName ?? "")
        if !name.isEmpty {
            if name.contains("/") { return "file:" + name }
            // A filename can identify a nonstandard camera. Never use it to
            // override two explicit, contradictory camera identifiers.
            if canonical.isEmpty, ResolveCSVNormalization.extractCombinedMaterialKey(record.videoCode).isEmpty { return "file:" + name }
        }
        return canonical
    }

    private static func buildMetadataIndex(_ entries: [PersistedSlateMetadata], warnings: inout [String]) -> [String: MetadataValue] {
        var result: [String: MetadataValue] = [:]
        // A shoot often repeats one date and a few frame rates across thousands
        // of sidecars. Cache pure normalization only for this merge, with a
        // fixed cap so arbitrary unique input cannot grow another unbounded map.
        var normalizedFPS: [String: String] = [:]
        var normalizedDays: [String: String] = [:]
        func normalized(_ raw: String?, cache: inout [String: String], using normalize: (String?) -> String) -> String {
            let key = raw ?? ""
            if let value = cache[key] { return value }
            let value = normalize(raw)
            if cache.count < 256 { cache[key] = value }
            return value
        }
        let valid = entries.filter { !$0.materialKey.isEmpty }
        let groups = Dictionary(grouping: valid, by: \.materialKey)
        var keyOrder: [String] = []
        var seenKeys = Set<String>()
        for entry in valid where seenKeys.insert(entry.materialKey).inserted { keyOrder.append(entry.materialKey) }
        for key in keyOrder {
            guard let group = groups[key] else { continue }
            let fps = Set(group.map {
                normalized($0.sensorFps, cache: &normalizedFPS, using: ResolveCSVNormalization.normalizeCameraFPS)
            }.filter { !$0.isEmpty })
            let days = Set(group.map {
                normalized($0.shootDay, cache: &normalizedDays, using: ResolveCSVNormalization.normalizeShootDay)
            }.filter { !$0.isEmpty })
            if fps.count > 1 { warnings.append("\(ResolveCSVNormalization.canonicalKeyToMaterialPrefix(key)) 的 slate.txt 存在互相冲突或无效的 Sensor FPS，Camera FPS 不会写入。") }
            if days.count > 1 { warnings.append("\(ResolveCSVNormalization.canonicalKeyToMaterialPrefix(key)) 的 slate.txt 存在互相冲突的 Shot Date，Shoot Day 不会写入。") }
            let value = MetadataValue(sensorFPS: fps.count == 1 ? (fps.first ?? "") : "", shootDay: days.count == 1 ? (days.first ?? "") : "")
            if !value.sensorFPS.isEmpty || !value.shootDay.isEmpty { result[key] = value }
        }
        return result
    }

    private static func buildRowIndex(_ rows: [[String]], columns: ResolveColumnIndexes, warnings: inout [String]) -> [String: [Int]] {
        var result: [String: [Int]] = [:]
        for (index, row) in rows.enumerated() {
            let identity = identify(row, columns: columns)
            if identity.conflict { warnings.append("CSV 第 \(index + 2) 行的卷名与文件名指向不同素材，已跳过该行。") }
            else if !identity.key.isEmpty { result[identity.key, default: []].append(index) }
        }
        return result
    }

    private static func identify(_ row: [String], columns: ResolveColumnIndexes) -> (key: String, conflict: Bool) {
        let reelKeys = Set(columns.reelName.map { ResolveCSVNormalization.extractCombinedMaterialKey(row[$0]) }.filter { !$0.isEmpty })
        let fileKeys = Set((columns.fileName + columns.clipName + columns.clipDirectory).map { ResolveCSVNormalization.extractCombinedMaterialKey(row[$0]) }.filter { !$0.isEmpty })
        if reelKeys.count > 1 || fileKeys.count > 1 { return ("", true) }
        if let reel = reelKeys.first, let file = fileKeys.first, reel != file { return ("", true) }
        let cards = Set(columns.reelName.compactMap { ResolveCSVNormalization.parseCardNumber(row[$0]).map { "\($0.camera):\($0.reel)" } })
        let clips = Set((columns.clipName + columns.fileName).compactMap { ResolveCSVNormalization.extractLooseClipOrdinal(row[$0]) })
        if cards.count > 1 || clips.count > 1 { return ("", true) }
        let separate = cards.first.flatMap { card in clips.first.map { "\(card):\($0)" } } ?? ""
        let combined = reelKeys.first ?? fileKeys.first ?? ""
        if !separate.isEmpty, !combined.isEmpty, separate != combined { return ("", true) }
        return (combined.isEmpty ? separate : combined, false)
    }

    private static func write(_ value: String, field: String, column: Int, row: Int, headers: [String], rows: inout [[String]], changes: inout [ResolveCSVChange], updatedRows: inout Set<Int>) {
        guard column >= 0 else { return }
        let previous = ResolveCSVNormalization.clean(rows[row][column])
        guard previous != value else { return }
        rows[row][column] = value
        changes.append(ResolveCSVChange(rowIndex: row, field: field, header: headers[column], previous: previous, next: value))
        updatedRows.insert(row)
    }

    /// Sparse edits replace the original cell byte-for-byte. They deliberately
    /// do not trim before equality, matching the retained Worker snapshot path.
    private static func applySparseEdit(_ value: String, column: Int, row: Int, headers: [String], rows: inout [[String]], changes: inout [ResolveCSVChange], updatedRows: inout Set<Int>) {
        let previous = rows[row][column]
        guard previous != value else { return }
        rows[row][column] = value
        changes.append(ResolveCSVChange(rowIndex: row, field: "edit", header: headers[column], previous: previous, next: value))
        updatedRows.insert(row)
    }

    private static func normalizedRow(_ source: [String], width: Int) -> [String] {
        var row = Array(source.prefix(width))
        if row.count < width { row.append(contentsOf: repeatElement("", count: width - row.count)) }
        return row
    }

    private static func rowDisplayName(_ row: [String], columns: ResolveColumnIndexes) -> String {
        for index in columns.fileName where !ResolveCSVNormalization.clean(row[index]).isEmpty { return ResolveCSVNormalization.clean(row[index]) }
        for index in columns.reelName where !ResolveCSVNormalization.clean(row[index]).isEmpty { return ResolveCSVNormalization.clean(row[index]) }
        return ""
    }
}
