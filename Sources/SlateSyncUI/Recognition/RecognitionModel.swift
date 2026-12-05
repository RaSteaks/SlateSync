import Foundation
import Observation
import SlateSyncDomain

// Product copy uses the shared launch language; user content stays verbatim.

/// Mutable, secret-free result projection owned by the window session. Every
/// commit is converted back to the persisted canonical record shape.
struct EditableRecognitionRecord: Identifiable, Hashable, Sendable {
    let id: String
    let sourcePage: Int?
    var cardNumber: String
    var videoCode: String
    var scene: String
    var shot: String
    var take: String
    var takeStatus: String
    var description: String
    var comments: String
    let shotSize: String?
    let cameraPosition: String?
    let confidence: RecognitionConfidence?
    var sourceSelection: ResolveSourceIdentity?
    var takeCandidates: [String]?
    var sourceFileName = ""
    var cameraFps = ""
    var shootDay = ""
    var reviewRequiredFields: [String]?

    init(_ value: RecognitionRecord) {
        id = value.id; sourcePage = value.sourcePage; cardNumber = value.cardNumber ?? ""
        videoCode = value.videoCode ?? ""; scene = value.scene ?? ""; shot = value.shot ?? ""
        take = value.take ?? ""; takeStatus = value.takeStatus?.rawValue ?? ""
        description = value.description ?? ""; comments = value.comments ?? ""
        shotSize = value.shotSize; cameraPosition = value.cameraPosition
        confidence = value.confidence; reviewRequiredFields = value.reviewRequiredFields
        takeCandidates = value.takeCandidates
    }

    init(_ value: PersistedRecognitionRecord, fallbackID: String) {
        sourceSelection = value.sourceSelection
        sourceFileName = value.sourceFileName ?? ""; cameraFps = value.cameraFps ?? ""; shootDay = value.shootDay ?? ""
        id = value.id ?? fallbackID; sourcePage = value.sourcePage; cardNumber = value.cardNumber ?? ""
        videoCode = value.videoCode ?? ""; scene = value.scene ?? ""; shot = value.shot ?? ""
        take = value.take ?? ""; takeStatus = value.takeStatus?.rawValue ?? ""
        description = value.description ?? ""; comments = value.comments ?? ""
        shotSize = value.shotSize; cameraPosition = value.cameraPosition
        confidence = value.confidence; reviewRequiredFields = value.reviewRequiredFields
        takeCandidates = value.takeCandidates
    }

    // Show the confirmed source in the existing editable match column.
    // Clearing it lets the operator reopen a collision without losing other edits.
    var displayedSourceName: String {
        guard let sourceSelection else { return sourceFileName }
        return sourceSelection.path.nilIfEmpty ?? sourceSelection.file
    }

    var persisted: PersistedRecognitionRecord {
        PersistedRecognitionRecord(
            id: id,
            sourcePage: sourcePage,
            cardNumber: cardNumber.nilIfEmpty,
            videoCode: videoCode.nilIfEmpty,
            scene: scene.nilIfEmpty,
            shot: shot.nilIfEmpty,
            take: take.nilIfEmpty,
            takeStatus: LegacyTakeStatusAdapter.status(from: takeStatus),
            description: description.nilIfEmpty,
            comments: comments.nilIfEmpty,
            shotSize: shotSize,
            cameraPosition: cameraPosition,
            sourceSelection: sourceSelection, sourceFileName: sourceFileName.nilIfEmpty, cameraFps: cameraFps.nilIfEmpty, shootDay: shootDay.nilIfEmpty,
            confidence: confidence,
            reviewRequiredFields: reviewRequiredFields, takeCandidates: takeCandidates
        )
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

/// Restoring a persisted choice must not silently substitute a different
/// Provider or model. Availability is validated only when recognition starts;
/// an explicit Provider change may clear an incompatible model draft.
struct RecognitionOptionSelection: Equatable {
    let providerID: String
    let modelID: String

    static func restored(
        task: TaskData?,
        project: ProjectSettings
    ) -> Self {
        Self(
            // Empty tasks inherit only explicit project defaults. View-local
            // state belongs to the previously selected task and is never a
            // valid fallback for a new task identity.
            providerID: task?.provider ?? project.providerId ?? "",
            modelID: task?.model ?? project.modelId ?? ""
        )
    }

    static func selectingProvider(
        _ providerID: String,
        currentModelID: String,
        availableModels: [ModelData]
    ) -> Self {
        Self(
            providerID: providerID,
            modelID: availableModels.contains(where: { $0.id == currentModelID }) ? currentModelID : ""
        )
    }
}

/// Project-scoped recognition owner. It survives route changes because the
/// composition root retains it with the window session, not with the view.
@MainActor @Observable
public final class RecognitionModel {
    public private(set) var projectID: String?
    public private(set) var operation: OperationState = .idle
    public private(set) var progress: RecognitionProgress?
    public private(set) var result: RecognitionData?
    /// The task whose records are currently represented by the successful
    /// result. Window-level actions use this identity before opening Results.
    public private(set) var resultTaskID: String?
    public private(set) var operationID: UUID?
    public private(set) var providers: [ProviderSummary] = []
    public private(set) var models: [ModelData] = []
    public private(set) var optionsOperation: OperationState = .idle
    public private(set) var resultTableID = UUID()
    public private(set) var slateCSVRecords: [SlateCsvRecord] = []
    public private(set) var slateCSVFilename: String?
    public var flushEditor: (@MainActor () throws -> Void)?
    public var permitsNewOperation: (@MainActor () -> Bool)?
    private(set) var editableRecords: [EditableRecognitionRecord] = [] {
        didSet { projection = nil }
    }
    @ObservationIgnored private var projection: [ResolveSlateRecord]?
    private(set) var filteredIndices: [Int]?
    private(set) var resultJump: CSVWorksheetJump?
    func requestRecord(_ index: Int) {
        filterStatus(nil)
        guard editableRecords.indices.contains(index) else { return }
        resultJump = .init(tableID: resultTableID, row: index, column: 0)
    }
    private(set) var selectedStatus: String?
    var displayedRecords: [EditableRecognitionRecord] {
        filteredIndices?.compactMap { editableRecords.indices.contains($0) ? editableRecords[$0] : nil } ?? editableRecords
    }

    func filterStatus(_ status: String?) {
        guard commitVisibleEditor() else { return }
        selectedStatus = status
        filteredIndices = status.map { selected in editableRecords.indices.filter { editableRecords[$0].takeStatus == selected } }
        resultTableID = UUID()
    }

    func accept(_ cell: CSVWorksheetCell, commit: ([PersistedRecognitionRecord]) -> Void) {
        guard let index = sourceIndex(cell.row), (2...5).contains(cell.column) else { return }
        let field = ["scene", "shot", "take", "takeStatus"][cell.column - 2]
        editableRecords[index].reviewRequiredFields?.removeAll { $0 == field }
        commit(editableRecords.map(\.persisted))
    }

    func sourceIndex(_ row: Int) -> Int? {
        if let filteredIndices { return filteredIndices.indices.contains(row) ? filteredIndices[row] : nil }
        return editableRecords.indices.contains(row) ? row : nil
    }

    func restoreReview(_ records: [PersistedRecognitionRecord], commit: ([PersistedRecognitionRecord]) -> Void) {
        guard !locksDisplayedTask, commitVisibleEditor() else { return }
        editableRecords = records.enumerated().map { .init($0.element, fallbackID: "restored-\($0.offset)") }
        filteredIndices = nil; selectedStatus = nil; resultTableID = UUID()
        commit(records)
    }

    func addRecord(commit: ([PersistedRecognitionRecord]) -> Void) {
        guard commitVisibleEditor() else { return }
        filterStatus(nil)
        let id = UUID().uuidString
        editableRecords.append(.init(.init(id: id), fallbackID: id))
        commit(editableRecords.map(\.persisted))
    }

    func removeRecord(_ row: Int, commit: ([PersistedRecognitionRecord]) -> Void) {
        guard commitVisibleEditor(), let index = sourceIndex(row) else { return }
        editableRecords.remove(at: index)
        filterStatus(nil)
        commit(editableRecords.map(\.persisted))
    }

    private let service: any WorkspaceWorkflowServing & LocalSlateWorkflowServing
    private let settings: any GlobalSettingsWorkflowServing
    public private(set) var runningTaskID: String?
    private var displayedTaskID: String?
    private var localWork: Task<Void, Never>?
    public private(set) var localOperation: OperationState = .idle
    private var initialFlush: Task<Void, Error>?
    public var locksDisplayedTask: Bool {
        localOperation.isRunning || (operation.isRunning && (runningTaskID == nil || displayedTaskID == runningTaskID))
    }

    /// Only the immutable network request can continue after task selection.
    /// Local imports and generation publish into an editor and must drain first.
    public func prepareTaskSwitch() async {
        localWork?.cancel(); await localWork?.value
        if runningTaskID != nil { _ = try? await initialFlush?.value }
        else { await drain() }
    }

    public func waitForCompletion() async { await recognitionTask?.value }

    private var recognitionTask: Task<Void, Never>?
    private var progressTask: Task<Void, Never>?
    private var cancelTask: Task<Void, Never>?
    private var optionsGeneration = 0
    public var didImportLocalSheet: (@MainActor ([SlateCsvRecord], String) -> Void)?
    public var didComplete: (@MainActor (NativeRecognitionRequest, RecognitionData) async throws -> Void)?

    public init(
        service: any WorkspaceWorkflowServing & LocalSlateWorkflowServing,
        settings: any GlobalSettingsWorkflowServing
    ) {
        self.service = service
        self.settings = settings
    }

    /// Provider and model eligibility is projected by Workflow. The view
    /// never reconstructs catalog, credential, or capability rules.
    public func loadOptions() async {
        optionsGeneration += 1
        let request = optionsGeneration
        optionsOperation = .running(label: L10n.tr("正在读取识别选项…"))
        do {
            let projection = try await settings.globalSettings()
            guard optionsGeneration == request else { return }
            providers = projection.providers.filter(\.configured)
            models = projection.models.filter(Self.isEligible)
            optionsOperation = .idle
        } catch {
            guard optionsGeneration == request else { return }
            optionsOperation = .failed(ProductPrivacy.error(error))
        }
    }

    public func availableModels(providerID: String) -> [ModelData] {
        models.filter { $0.providers.contains(providerID) }
    }

    public func canRecognize(providerID: String, modelID: String) -> Bool {
        providers.contains(where: { $0.id == providerID }) &&
            availableModels(providerID: providerID).contains(where: { $0.id == modelID })
    }

    public func recognize(_ request: NativeRecognitionRequest, flush: @escaping @MainActor () async throws -> Void) {
        guard permitsNewOperation?() != false else { return }
        // The canceled worker may finish before its service-side cancellation.
        // Keep admission closed until both owners have drained so a late cancel
        // cannot target or repaint a newly started operation.
        guard recognitionTask == nil, cancelTask == nil else { return }
        guard commitVisibleEditor() else { return }
        guard let providerID = request.providerID,
              let modelID = request.modelID,
              canRecognize(providerID: providerID, modelID: modelID) else {
            operation = .failed(SlateSyncError(
                code: "RECOGNITION_OPTION_UNAVAILABLE",
                message: L10n.tr("所选 Provider 或模型当前不可用，请刷新后重试")
            ))
            return
        }
        let id = UUID()
        projectID = request.projectID
        displayedTaskID = request.taskID
        runningTaskID = request.taskID
        let flushTask = Task { try await flush() }
        initialFlush = flushTask
        operationID = id
        operation = .running(label: L10n.tr("准备识别…"))
        progress = nil
        result = nil
        resultTaskID = nil
        recognitionTask = Task { [weak self] in
            guard let self else { return }
            // File-import security scope remains paired for the complete
            // media/OCR/network operation, including cancellation and errors.
            let scopedURL: URL? = switch request.input {
            case .file(let url): url
            case .bytes: nil
            }
            let accessed = scopedURL?.startAccessingSecurityScopedResource() == true
            defer { if accessed { scopedURL?.stopAccessingSecurityScopedResource() } }
            var terminalState: OperationState = .idle
            do {
                try await flushTask.value
                try Task.checkCancellation()
                // Await stream registration before dispatch so progress and
                // execution share the same lazily constructed coordinator.
                let stream = await service.recognitionProgress(projectID: request.projectID)
                try Task.checkCancellation()
                observeProgress(stream, projectID: request.projectID, operationID: id)
                let value = try await service.recognize(request)
                try Task.checkCancellation()
                guard operationID == id else { return }
                try await didComplete?(request, value)
                if displayedTaskID == request.taskID {
                    result = value
                    filteredIndices = nil; selectedStatus = nil
                    editableRecords = value.result.records.map(EditableRecognitionRecord.init)
                    resultTaskID = request.taskID
                    resultTableID = UUID()
                }
                terminalState = .succeeded(message: L10n.tr("已识别 {0} 条场记", [String(describing: value.result.records.count)]))
            } catch {
                guard operationID == id else { return }
                let wrapped = ProductPrivacy.error(error)
                terminalState = error is CancellationError || wrapped.code == "RECOGNITION_CANCELED" ? .canceled : .failed(wrapped)
            }
            await finishOperation(id, state: terminalState)
        }
    }

    public func importSlateCSV(_ data: Data, filename: String, projectID: String, flush: @escaping @MainActor () async throws -> Void) {
        // File-panel completions can arrive after a Library/close barrier has
        // disabled the view. Enforce admission again at the operation owner.
        guard permitsNewOperation?() != false else { return }
        if let runningTaskID, let target = displayedTaskID, target != runningTaskID {
            runLocal(target: target, flush: flush) { [self] in
                let rows = try await service.decodeSlateCSV(data)
                try Task.checkCancellation()
                guard displayedTaskID == target else { throw CancellationError() }
                slateCSVRecords = rows; slateCSVFilename = filename
                didImportLocalSheet?(rows, filename)
            }
            return
        }
        // Local CSV processing is a required capability of this model.
        guard recognitionTask == nil, cancelTask == nil else { return }
        guard commitVisibleEditor() else { return }
        let id = UUID()
        self.projectID = projectID
        operationID = id
        operation = .running(label: L10n.tr("正在读取场记 CSV…"))
        resultTaskID = nil
        recognitionTask = Task { [self] in
            var terminalState: OperationState = .idle
            do {
                try await flush()
                let records = try await service.decodeSlateCSV(data)
                try Task.checkCancellation()
                if operationID == id {
                    slateCSVRecords = records
                    slateCSVFilename = filename
                    didImportLocalSheet?(records, filename)
                    terminalState = .succeeded(message: L10n.tr("已载入 {0} 条本地场记", [String(describing: records.count)]))
                }
            } catch {
                if operationID == id {
                    terminalState = error is CancellationError ? .canceled : .failed(ProductPrivacy.error(error))
                }
            }
            await finishOperation(id, state: terminalState)
        }
    }

    public func generateLocalRecords(
        flush: @escaping @MainActor () async throws -> Void,
        commit: @escaping @MainActor ([PersistedRecognitionRecord], String) -> Void,
        taskID: String? = nil
    ) {
        guard permitsNewOperation?() != false else { return }
        if let runningTaskID, let target = taskID, target == displayedTaskID, target != runningTaskID, !slateCSVRecords.isEmpty {
            let input = slateCSVRecords, filename = slateCSVFilename ?? L10n.tr("场记 CSV")
            runLocal(target: target, flush: flush) { [self] in
                let rows = await service.localSlateRecords(input)
                try Task.checkCancellation()
                guard displayedTaskID == target else { throw CancellationError() }
                filteredIndices = nil; selectedStatus = nil; resultTableID = UUID()
                editableRecords = rows.enumerated().map { .init($0.element, fallbackID: "local-\($0.offset)") }
                resultTaskID = target
                commit(rows, filename)
            }
            return
        }
        guard recognitionTask == nil, cancelTask == nil, !slateCSVRecords.isEmpty else { return }
        guard commitVisibleEditor() else { return }
        let id = UUID()
        operationID = id
        operation = .running(label: L10n.tr("正在生成本地结果…"))
        resultTaskID = nil
        let records = slateCSVRecords
        let filename = slateCSVFilename ?? L10n.tr("场记 CSV")
        recognitionTask = Task { [self] in
            var terminalState: OperationState = .idle
            do {
                try await flush()
                let value = await service.localSlateRecords(records)
                try Task.checkCancellation()
                if operationID == id {
                    // A local result must not retain a previous Provider response.
                    result = nil
                    resultTableID = UUID()
                    filteredIndices = nil; selectedStatus = nil
                    editableRecords = value.enumerated().map { EditableRecognitionRecord($0.element, fallbackID: "slate-csv-\($0.offset)") }
                    resultTaskID = taskID
                    commit(value, filename)
                    terminalState = .succeeded(message: L10n.tr("已生成 {0} 条本地结果", [String(describing: value.count)]))
                }
            } catch {
                if operationID == id {
                    terminalState = error is CancellationError ? .canceled : .failed(ProductPrivacy.error(error))
                }
            }
            await finishOperation(id, state: terminalState)
        }
    }

    private func runLocal(target: String, flush: @escaping @MainActor () async throws -> Void,
                          action: @escaping @MainActor () async throws -> Void) {
        guard localWork == nil, commitVisibleEditor() else { return }
        localOperation = .running(label: L10n.tr("正在读取场记 CSV…"))
        localWork = Task { [self] in
            defer { localWork = nil }
            do {
                try await flush()
                try Task.checkCancellation()
                guard displayedTaskID == target else { throw CancellationError() }
                try await action()
                localOperation = .succeeded(message: L10n.tr("本地场记已更新"))
            } catch is CancellationError { localOperation = .canceled }
            catch { localOperation = .failed(ProductPrivacy.error(error)) }
        }
    }

    public func cancel() {
        // A worker can still be draining progress after relinquishing its ID.
        // It no longer accepts cancellation, even before its terminal state is published.
        guard let projectID, let task = recognitionTask, let id = operationID, cancelTask == nil else { return }
        initialFlush?.cancel()
        operation = .running(label: L10n.tr("正在取消…"))
        // Cancel the captured task before awaiting the service; a cancellation
        // during flush must never start a new request after cancel returned.
        task.cancel()
        cancelTask = Task {
            await service.cancelRecognition(projectID: projectID)
            await task.value
            // After finishOperation cleared the identity, operationID == id
            // can only mean the task never reached a terminal state itself;
            // never overwrite a result the task already wrote.
            if operationID == id, operation.isRunning { operation = .canceled }
            cancelTask = nil
        }
    }

    private func commitVisibleEditor() -> Bool {
        // Entering running disables result mutations. Commit the still-mounted
        // cell first so its final 250 ms draft is accepted by receiveResult.
        do { try flushEditor?(); return true }
        catch { operation = .failed(ProductPrivacy.error(error)); return false }
    }

    /// Picker read failures belong to this operation surface, not the media
    /// preparation owner that happens to share the surrounding input form.
    public func report(_ error: Error) {
        operation = .failed(ProductPrivacy.error(error))
    }

    public func drain() async {
        localWork?.cancel(); await localWork?.value
        cancel()
        if let cancelTask { await cancelTask.value }
        if let recognitionTask { await recognitionTask.value }
        progressTask?.cancel()
        if let progressTask { await progressTask.value }
        recognitionTask = nil
        progressTask = nil
    }

    public func load(task: TaskData?) {
        guard runningTaskID != nil || (recognitionTask == nil && cancelTask == nil) else { return }
        localOperation = .idle
        displayedTaskID = task?.id
        resultJump = nil
        // A task switch invalidates the previous operation message and its
        // route action; otherwise a success from task A could open task B's
        // result table after the user changes selection.
        if runningTaskID == nil {
            operation = .idle
            progress = nil
            operationID = nil
        }
        result = nil
        resultTaskID = nil
        resultTableID = UUID()
        slateCSVRecords = task?.production?.localRows ?? []
        slateCSVFilename = task?.production?.slateCSVSource
        selectedStatus = nil; filteredIndices = nil
        let records = task?.editedRecords ?? task?.result?.records ?? []
        editableRecords = records.enumerated().map {
            EditableRecognitionRecord($0.element, fallbackID: "persisted-\($0.offset)")
        }
    }

    /// Recognition and Resolve share one native cell editor, including its
    /// marked-text barrier, keyboard semantics and delayed commit behavior.
    public var resultTable: ResolveCSVTable {
        ResolveCSVTable(headers: [L10n.tr("卡号"), L10n.tr("素材编号"), L10n.tr("场"), L10n.tr("镜"), L10n.tr("次"), L10n.tr("状态"), L10n.tr("描述"), L10n.tr("备注"), L10n.tr("匹配文件名"), "Camera FPS", "Shoot Day"],
            rows: displayedRecords.map { [$0.cardNumber, $0.videoCode, $0.scene, $0.shot, $0.take, $0.takeStatus, $0.description, $0.comments, $0.displayedSourceName, $0.cameraFps, $0.shootDay] },
            format: .init())
    }

    public func receiveResult(_ cell: CSVCellCommit, commit: @MainActor ([PersistedRecognitionRecord]) -> Void) {
        guard cell.tableID == resultTableID, cell.revision == 0, !locksDisplayedTask,
              let source = sourceIndex(cell.rowID) else { return }
        let fields: [WritableKeyPath<EditableRecognitionRecord, String>] = [\.cardNumber, \.videoCode, \.scene, \.shot, \.take, \.takeStatus, \.description, \.comments, \.sourceFileName, \.cameraFps, \.shootDay]
        guard fields.indices.contains(cell.columnID) else { return }
        update(recordID: editableRecords[source].id, path: fields[cell.columnID], value: cell.value, commit: commit)
    }

    public var resolveRecords: [ResolveSlateRecord] {
        // Preserve canonical status and material identity when adapting the
        // editable record projection to the existing SM-05 merger.
        _ = editableRecords
        if let projection { return projection }
        let records = editableRecords.map { row in
            let record = row.persisted
            return ResolveSlateRecord(cardNumber: record.cardNumber, videoCode: record.videoCode,
                scene: record.scene, shot: record.shot, take: record.take, takeStatus: record.takeStatus,
                comments: record.comments, sourceFileName: record.sourceFileName, cameraFps: record.cameraFps, shootDay: record.shootDay, reviewRequiredFields: record.reviewRequiredFields ?? [],
                sourceSelection: record.sourceSelection, takeCandidates: record.takeCandidates)
        }
        projection = records
        return records
    }

    /// The caller owns the current merge generation. Update a confirmed group
    /// together so autosave/undo never sees a partially reconciled Take.
    func confirmTake(_ take: String, conflict: ResolveTakeConflict, commit: ([PersistedRecognitionRecord]) -> Void) {
        guard !locksDisplayedTask, conflict.values.contains(take),
              conflict.records.allSatisfy(editableRecords.indices.contains) else { return }
        for index in conflict.records {
            editableRecords[index].take = take
            editableRecords[index].takeCandidates = nil
            editableRecords[index].reviewRequiredFields?.removeAll { $0 == "take" }
        }
        // The result grid may still be mounted behind the CSV tab. These
        // edits originated outside its native editor and need a new snapshot.
        resultTableID = UUID()
        commit(editableRecords.map(\.persisted))
    }

    func selectSource(_ option: ResolveSourceOption, record: Int, commit: ([PersistedRecognitionRecord]) -> Void) {
        guard !locksDisplayedTask, option.selectable, editableRecords.indices.contains(record) else { return }
        editableRecords[record].sourceSelection = option.identity
        resultTableID = UUID()
        commit(editableRecords.map(\.persisted))
    }

    func update(
        recordID: String,
        path: WritableKeyPath<EditableRecognitionRecord, String>,
        value: String,
        commit: @MainActor ([PersistedRecognitionRecord]) -> Void
    ) {
        guard let index = editableRecords.firstIndex(where: { $0.id == recordID }) else { return }
        if path == \.sourceFileName, value == editableRecords[index].displayedSourceName { return }
        if path == \.takeStatus, !value.isEmpty, LegacyTakeStatusAdapter.status(from: value) == nil {
            operation = .failed(.init(code: "TAKE_STATUS", message: L10n.tr("请选择过条、保条、废条或待定。")))
            resultTableID = UUID()
            return
        }
        editableRecords[index][keyPath: path] = path == \.takeStatus ? (LegacyTakeStatusAdapter.status(from: value)?.rawValue ?? "") : value
        if path == \.take { editableRecords[index].takeCandidates = nil }
        if path == \.sourceFileName || path == \.cardNumber || path == \.videoCode {
            editableRecords[index].sourceSelection = nil
        }
        // Editing a specific core field acknowledges that field only; other
        // automatic repairs retain their review markers across autosave/reopen.
        let fields: [(WritableKeyPath<EditableRecognitionRecord, String>, String)] = [
            (\.scene, "scene"), (\.shot, "shot"), (\.take, "take"), (\.takeStatus, "takeStatus")
        ]
        if let field = fields.first(where: { $0.0 == path })?.1 {
            editableRecords[index].reviewRequiredFields?.removeAll { $0 == field }
        }
        commit(editableRecords.map(\.persisted))
    }

    private func observeProgress(_ stream: AsyncStream<RecognitionProgress>, projectID: String, operationID: UUID) {
        progressTask?.cancel()
        progressTask = Task { [weak self] in
            guard let self else { return }
            for await value in stream {
                guard !Task.isCancelled, self.operationID == operationID,
                      self.projectID == projectID, self.recognitionTask != nil else { return }
                progress = value
                operation = .running(label: value.message)
            }
        }
    }

    private func finishOperation(_ id: UUID, state: OperationState) async {
        guard operationID == id else { return }
        runningTaskID = nil
        initialFlush = nil
        // Clear the identity first: from here on no late cancel, progress
        // event, or completion continuation may adopt this operation — e.g.
        // a cancel() that lands while the progress task is still draining
        // must not repaint a .succeeded result as .canceled.
        operationID = nil
        progressTask?.cancel()
        await progressTask?.value
        progressTask = nil
        recognitionTask = nil
        // Publish completion only after cleanup. An observer of success may
        // immediately load another task or cancel; both must see released owners.
        operation = state
    }

    private nonisolated static func isEligible(_ model: ModelData) -> Bool {
        if model.verifiedAvailable == false { return false }
        // The workbench can dispatch only a probe-confirmed pair. Discovery
        // declarations are shown in Settings but never treated as validation.
        return model.capabilityStatus == .verified
    }
}
