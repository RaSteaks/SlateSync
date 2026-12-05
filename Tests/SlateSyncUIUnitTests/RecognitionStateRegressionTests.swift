import SlateSyncDomain
import SlateSyncWorkflow
import Synchronization
@testable import SlateSyncUI
import XCTest

/// Regression freeze for review finding #7: the recognition state machine
/// must clear its operationID when an operation finishes (success or cancel),
/// so a late cancel or progress event can never adopt or repaint a finished
/// operation — e.g. a cancel that lands while finishOperation is still
/// draining the progress task must not overwrite .succeeded with .canceled.
@MainActor
final class RecognitionStateRegressionTests: XCTestCase {
    func testEditingCoreFieldAcknowledgesOnlyThatReviewMarker() {
        let model = RecognitionModel(service: RecognitionStateFake(), settings: RecognitionSettingsFake())
        model.load(task: .init(editedRecords: [
            .init(id: "review", cardNumber: "A001", videoCode: "C001", scene: "1", shot: "18", take: "2",
                  reviewRequiredFields: ["shot", "take"])
        ]))
        var saved: [PersistedRecognitionRecord] = []
        model.receiveResult(.init(tableID: model.resultTableID, rowID: 0, columnID: 3, revision: 0, value: "19")) {
            saved = $0
        }
        XCTAssertEqual(saved.first?.reviewRequiredFields, ["take"])
        XCTAssertEqual(model.resolveRecords.first?.reviewRequiredFields, ["take"])
    }

    func testConflictDecisionSurvivesReopenAndExportsOnlyChosenDay() async throws {
        let model = RecognitionModel(service: RecognitionStateFake(), settings: RecognitionSettingsFake())
        model.load(task: .init(editedRecords: [
            .init(id: "one", sourcePage: 1, cardNumber: "A001", videoCode: "C001", scene: "3", shot: "2",
                  reviewRequiredFields: ["take"], takeCandidates: ["01", "02"])
        ]))
        let csv = Data("File Name,Shoot Day,Scene,Shot,Take\nA001C001.mov,D1,,,\nA001C001.mov,D2,,,\n".utf8)
        let engine = SM05WorkflowServices()
        let pending = try await engine.previewMerge(source: csv, records: model.resolveRecords, preserveTemplate: true)
        let source = try XCTUnwrap(ResolveCSVView.diagnosticsRows(pending).first?.conflict?.sourceOptions?.last)
        var saved: [PersistedRecognitionRecord] = []
        model.selectSource(source, record: 0) { saved = $0 }
        let take = try await engine.previewMerge(source: csv, records: model.resolveRecords, preserveTemplate: true)
        let decision = try XCTUnwrap(ResolveCSVView.diagnosticsRows(take).first?.conflict?.takeConflict)
        XCTAssertEqual(decision.values, ["01", "02"])
        model.confirmTake("02", conflict: decision) { saved = $0 }
        let task = try JSONEncoder().encode(TaskData(editedRecords: saved))
        model.load(task: try JSONDecoder().decode(TaskData.self, from: task))
        let artifact = try await engine.mergeAndEncode(source: csv, records: model.resolveRecords, preserveTemplate: true)
        let table = try await ResolveCSVEngine().decode(artifact.data)
        XCTAssertEqual(table.rows, [["A001C001.mov", "D1", "", "", ""], ["A001C001.mov", "D2", "003", "02", "02"]])
        XCTAssertEqual(artifact.merge.statuses[0]?.status, "matched")
        XCTAssertEqual(model.resultTable.rows[0][8], "A001C001.mov")
        model.receiveResult(.init(tableID: model.resultTableID, rowID: 0, columnID: 8, revision: 0, value: "")) { saved = $0 }
        XCTAssertNil(saved.first?.sourceSelection)
        let reopened = try await engine.previewMerge(source: csv, records: model.resolveRecords, preserveTemplate: true)
        XCTAssertEqual(reopened.statuses[0]?.sourceOptions?.count, 2)
    }

    func testTakeChoicesReconcileOnlyRecordsForTheSameMaterial() async throws {
        let model = RecognitionModel(service: RecognitionStateFake(), settings: RecognitionSettingsFake())
        model.load(task: .init(editedRecords: [
            .init(id: "a", sourcePage: 1, cardNumber: "A001", videoCode: "C001", scene: "7", shot: "2", take: "01"),
            .init(id: "b", sourcePage: 2, cardNumber: "A001", videoCode: "C001", scene: "7", shot: "2", take: "1-2"),
            .init(id: "c", cardNumber: "A001", videoCode: "C002", scene: "7", shot: "2", take: "04")
        ]))
        let csv = Data("File Name,Scene,Shot,Take\nA001C001.mov,,,\nA001C002.mov,,,\n".utf8)
        let engine = SM05WorkflowServices()
        let before = try await engine.mergeAndEncode(source: csv, records: model.resolveRecords, preserveTemplate: true)
        XCTAssertEqual(before.merge.table.rows[0].last, "")
        let issues = ResolveCSVView.diagnosticsRows(before.merge).compactMap(\.conflict)
        XCTAssertEqual(issues.count, 1)
        let conflict = try XCTUnwrap(issues.first?.takeConflict)
        XCTAssertEqual(conflict.values, ["01", "1-2"])
        var saved: [PersistedRecognitionRecord] = []
        model.confirmTake("1-2", conflict: conflict) { saved = $0 }
        XCTAssertEqual(saved.map(\.take), ["1-2", "1-2", "04"])
        XCTAssertEqual(saved.compactMap(\.sourcePage), [1, 2])
        let after = try await engine.mergeAndEncode(source: csv, records: model.resolveRecords, preserveTemplate: true)
        XCTAssertEqual(after.merge.table.rows.map(\.last), ["1-2", "04"])
        XCTAssertFalse(after.merge.unresolvedStatuses.contains { $0.status == "conflict" })
    }

    private func startRecognition(_ model: RecognitionModel, taskID: String? = nil) {
        model.recognize(
            .init(projectID: "p1", input: .bytes(Data([0x01]), filename: "a.jpg"), filename: "a.jpg",
                taskID: taskID, providerID: "custom-test", modelID: "vision-test"),
            flush: {})
    }

    private func waitForTerminalState(_ model: RecognitionModel) async {
        for _ in 0..<1000 where model.operation.isRunning { await Task.yield() }
    }

    func testFinishOperationClearsOperationIDOnSuccess() async throws {
        let service = RecognitionStateFake()
        let model = RecognitionModel(service: service, settings: RecognitionSettingsFake())
        await model.loadOptions()
        XCTAssertTrue(model.canRecognize(providerID: "custom-test", modelID: "vision-test"))
        startRecognition(model)
        // Yield the main actor until the operation task parks at the service
        // gate, then let the service return success.
        for _ in 0..<16 { await Task.yield() }
        await service.openRecognize()
        await waitForTerminalState(model)
        guard case .succeeded = model.operation else { return XCTFail("识别应成功完成：\(model.operation)") }
        XCTAssertNotNil(model.result)
        // A finished operation owns no identity anymore: a late cancel or
        // progress event must not be able to adopt it.
        XCTAssertNil(model.operationID, "完成的操作必须清空 operationID")
        // Cancelling a finished operation is a no-op and cannot repaint it.
        model.cancel()
        guard case .succeeded = model.operation else { return XCTFail("已完成操作不得被取消改写：\(model.operation)") }
    }

    func testLoadingAnotherTaskClearsResultRouteIdentity() async throws {
        let service = RecognitionStateFake()
        let model = RecognitionModel(service: service, settings: RecognitionSettingsFake())
        await model.loadOptions()
        startRecognition(model, taskID: "task-a")
        for _ in 0..<16 { await Task.yield() }
        await service.openRecognize()
        await waitForTerminalState(model)

        XCTAssertEqual(model.resultTaskID, "task-a")
        // A window-level result action must not survive publication of a new
        // task, even when the previous operation had already succeeded.
        model.load(task: TaskData())
        XCTAssertNil(model.resultTaskID)
        XCTAssertEqual(model.operation, .idle)
    }

    func testFinishOperationClearsOperationIDOnCancel() async throws {
        let service = RecognitionStateFake()
        let model = RecognitionModel(service: service, settings: RecognitionSettingsFake())
        await model.loadOptions()
        startRecognition(model)
        for _ in 0..<16 { await Task.yield() }
        model.cancel()
        // The operation task observes cancellation and writes .canceled
        // itself; finishOperation then clears the identity.
        for _ in 0..<1000 where model.operationID != nil { await Task.yield() }
        XCTAssertNil(model.operationID, "取消完成的操作必须清空 operationID")
        await service.openCancel()
        for _ in 0..<100 { await Task.yield() }
        guard case .canceled = model.operation else { return XCTFail("取消后应为 canceled 状态：\(model.operation)") }
        // Admission has recovered: a fresh recognition runs to completion.
        await service.openRecognize()
        startRecognition(model)
        await waitForTerminalState(model)
        guard case .succeeded = model.operation else { return XCTFail("取消后应能再次识别：\(model.operation)") }
        XCTAssertNil(model.operationID)
    }
}

private final class RecognitionGate: Sendable {
    private let state = Mutex<(opened: Bool, waiters: [CheckedContinuation<Void, Never>])>((false, []))

    var isOpen: Bool { state.withLock { $0.opened } }

    func wait() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let resumeNow = state.withLock { st -> Bool in
                if st.opened { return true }
                st.waiters.append(continuation)
                return false
            }
            if resumeNow { continuation.resume() }
        }
    }

    func open() {
        let waiters = state.withLock { st -> [CheckedContinuation<Void, Never>] in
            st.opened = true
            let waiters = st.waiters
            st.waiters = []
            return waiters
        }
        waiters.forEach { $0.resume() }
    }
}

/// Service double whose recognition suspends on explicit gates so the test
/// can order completion against cancel deterministically.
// Explicit fixture capabilities match the production model constructors.
private actor RecognitionStateFake: WorkspaceWorkflowServing , ProjectContextWorkflowServing , LocalSlateWorkflowServing , ResolveExportWorkflowServing {
    let recognizeGate = RecognitionGate()
    let cancelGate = RecognitionGate()

    func openRecognize() { recognizeGate.open() }
    func openCancel() { cancelGate.open() }

    static let data = RecognitionData(
        provider: "custom-test", model: "vision-test", durationMs: 1, pageCount: 1,
        accuracyMode: .standard,
        ocr: .init(enabled: false, available: false, used: false, cacheHit: false, engine: "none",
            pageCount: 1, viewCount: 1, blockCount: 0, lowConfidenceBlockCount: 0, durationMs: 0),
        result: .init(sheetTitle: "t", records: [], warnings: [])
    )

    func recognize(_ request: NativeRecognitionRequest) async throws -> RecognitionData {
        // A real provider transport observes cancellation while a request is
        // in flight; emulate that instead of parking past cancellation.
        while !recognizeGate.isOpen {
            try Task.checkCancellation()
            await Task.yield()
        }
        return Self.data
    }

    func cancelRecognition(projectID: String) async { await cancelGate.wait() }

    func recognitionProgress(projectID: String) async -> AsyncStream<RecognitionProgress> {
        AsyncStream { $0.finish() }
    }

    func listTasks(projectID: String) async throws -> [TaskListItem] { [] }
    func loadTask(projectID: String, taskID: String) async throws -> TaskData { TaskData() }
    func saveTask(projectID: String, taskID: String?, task: TaskData) async throws -> String { taskID ?? "fake" }
    func deleteTask(projectID: String, taskID: String) async throws {}
    func decodeResolveCSV(_ data: Data) async throws -> ResolveCSVTable {
        throw SlateSyncError(code: "TEST_UNREACHABLE", message: "not part of this fixture", status: 500)
    }
    func encodeResolveCSV(_ table: ResolveCSVTable) async throws -> Data {
        throw SlateSyncError(code: "TEST_UNREACHABLE", message: "not part of this fixture", status: 500)
    }
    func resolveMaterialKeys(in table: ResolveCSVTable) async throws -> [String] {
        throw SlateSyncError(code: "TEST_UNREACHABLE", message: "not part of this fixture", status: 500)
    }
    func scanMetadata(directory: URL, options: SlateMetadataScanOptions) async throws -> ScanResult {
        throw SlateSyncError(code: "TEST_UNREACHABLE", message: "not part of this fixture", status: 500)
    }
    func closeProject(id: String) async throws {}
}

private struct RecognitionSettingsFake: GlobalSettingsWorkflowServing {
    private static let projection = GlobalSettingsProjection(
        values: .init(),
        customProviders: [],
        providers: [.init(id: "custom-test", label: "Custom Test", configured: true)],
        models: [Self.model],
        configuredCredentialProviderIDs: [],
        visionAvailable: true,
        paddleAvailable: false,
        runtime: .init(resolvedSettingCount: 0, globalConfigVersion: 1, environmentFileLoaded: false)
    )

    private static let model = ModelData(
        id: "vision-test", label: "Vision Test", description: "offline fixture",
        providers: ["custom-test"], verifiedAvailable: true, capabilityStatus: .verified
    )

    func globalSettings() async throws -> GlobalSettingsProjection { Self.projection }
    func saveGlobalSettings(values: GlobalSettingValues, customProviders: [CustomProviderConfiguration]) async throws -> GlobalSettingsProjection { Self.projection }
    func setProviderCredential(_ value: String?, providerID: String) async throws {}


    func discoverModels(providerID: String, forceRefresh: Bool) async throws -> ModelDiscoveryResult {
        throw SlateSyncError(code: "TEST_UNREACHABLE", message: "not part of this fixture", status: 500)
    }
    func probeModels(providerID: String, modelIDs: [String], progress: @escaping @Sendable (ModelProbeProgress) -> Void) async throws -> ModelProbeResult {
        throw SlateSyncError(code: "TEST_UNREACHABLE", message: "not part of this fixture", status: 500)
    }
    func cancelModelProbe(providerID: String) async {}
    func installPaddleOCR(progress: @escaping @Sendable (PaddleOcrInstallProgress) -> Void) async throws -> PaddleOcrInstallResult {
        throw SlateSyncError(code: "TEST_UNREACHABLE", message: "not part of this fixture", status: 500)
    }
    func cancelPaddleOCRInstallation() async {}
}
