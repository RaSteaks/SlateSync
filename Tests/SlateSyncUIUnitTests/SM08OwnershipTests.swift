import Foundation
import AppKit
import Darwin
import SlateSyncDomain
import SlateSyncPersistence
@testable import SlateSyncUI
@testable import SlateSyncWorkflow
import XCTest
import SwiftUI
import CryptoKit
import Synchronization

final class SM08OwnershipTests: XCTestCase {
    @MainActor
    func testLocalCompletionRefreshesOriginalTaskRowAndSearchProjection() async throws {
        let service = WorkspaceFake(rowCount: 0)
        let workspace = WorkspaceModel(service: service)
        try await workspace.activate(projectID: "p1")
        let id = try XCTUnwrap(workspace.selectedTaskID)
        let originalIDs = workspace.tasks.map(\.id)
        workspace.searchText = "本地完成.csv"
        XCTAssertTrue(workspace.filteredTasks.isEmpty)
        // A local result completes the selected draft without a list reload
        // or a second row. Subsequent edits keep the same completed identity.
        workspace.stageLocalRecords([.init(id: "row", scene: "1")], filename: "本地完成.csv")
        XCTAssertEqual(workspace.tasks.map(\.id), originalIDs)
        XCTAssertEqual(workspace.selectedTaskID, id)
        XCTAssertEqual(workspace.filteredTasks.first?.id, id)
        XCTAssertEqual(workspace.filteredTasks.first?.status, "completed")
        XCTAssertEqual(workspace.filteredTasks.first?.recordCount, 1)
        XCTAssertEqual(workspace.selectableTasks, workspace.filteredTasks)
        workspace.customPrompt = "完成后的修改"
        try await workspace.flush()
        let saved = await service.savedTasks.last
        XCTAssertEqual(saved?.id, id)
        XCTAssertEqual(saved?.status, "completed")
        try await workspace.close()
    }

    func testAutosaveFlushWritesOnlyLatestImmutableSnapshot() async throws {
        let probe = AutosaveProbe()
        let autosave = WorkspaceAutosave(delay: .seconds(30)) { projectID, taskID, snapshot in
            try await probe.write(projectID: projectID, taskID: taskID, snapshot: snapshot)
        }
        await autosave.schedule(projectID: "p1", taskID: "t1", snapshot: TaskData(customPrompt: "旧值"))
        await autosave.schedule(projectID: "p1", taskID: "t1", snapshot: TaskData(customPrompt: "最新值"))

        try await autosave.flush()

        let writes = await probe.snapshots
        let hasPending = await autosave.hasPendingChanges()
        XCTAssertEqual(writes.map(\.customPrompt), ["最新值"])
        XCTAssertFalse(hasPending)
    }

    func testAutosaveFailureRetainsSnapshotForRetry() async throws {
        let probe = AutosaveProbe(failuresRemaining: 1)
        let autosave = WorkspaceAutosave(delay: .seconds(30)) { projectID, taskID, snapshot in
            try await probe.write(projectID: projectID, taskID: taskID, snapshot: snapshot)
        }
        await autosave.schedule(projectID: "p1", taskID: "t1", snapshot: TaskData(customPrompt: "保留我"))

        do {
            try await autosave.flush()
            XCTFail("首次写入应失败")
        } catch {
            let hasPending = await autosave.hasPendingChanges()
            XCTAssertTrue(hasPending)
        }
        try await autosave.retry()

        let writes = await probe.snapshots
        let hasPending = await autosave.hasPendingChanges()
        XCTAssertEqual(writes.map(\.customPrompt), ["保留我"])
        XCTAssertFalse(hasPending)
    }

    @MainActor
    func testProjectMutationsStopAtFailedWorkspaceBarrier() async {
        let service = ProjectLibraryFake()
        let barrier = MutationBarrierProbe()
        let model = ProjectLibraryModel(service: service) {
            try await barrier.flush()
        }
        await model.load()
        let project = service.projectSummary

        await model.archive(project)
        await model.export(project, to: URL(fileURLWithPath: "/tmp/project.slatesync-project"))
        await model.importProject(from: URL(fileURLWithPath: "/tmp/import.slatesync-project"))
        await model.importLibrary(from: URL(fileURLWithPath: "/tmp/import.slatesync-library"))
        await model.relocateLibrary(to: URL(fileURLWithPath: "/tmp/library"))
        model.libraryNameDraft = "新项目库"
        await model.renameLibrary()
        model.requestDeletion(project)
        model.deletionConfirmation = project.name
        await model.confirmDeletion()

        let calls = await service.mutationCalls
        let flushes = await barrier.flushCount
        XCTAssertTrue(calls.isEmpty)
        XCTAssertEqual(flushes, 7)
        XCTAssertEqual(model.error?.code, "TEST_BARRIER")
        XCTAssertEqual(model.projectPendingDeletion?.id, project.id)
    }

    @MainActor
    func testArchiveAndDeleteTerminalFailuresFreezeFurtherMutations() async {
        for deletes in [false, true] {
            let service = ProjectLibraryFake()
            await service.failMutations(.init(code: "SQLITE_CLOSE", message: "Partial close", requiresRestart: true))
            let model = ProjectLibraryModel(service: service)
            var requestedRestart = false
            model.didRequireRestart = { requestedRestart = true }
            let project = service.projectSummary
            if deletes {
                model.requestDeletion(project)
                model.deletionConfirmation = project.name
                await model.confirmDeletion()
            } else {
                await model.archive(project)
            }
            XCTAssertTrue(model.libraryRestartRequired)
            XCTAssertTrue(requestedRestart)
            XCTAssertEqual(model.error?.code, "SQLITE_CLOSE")
            // Late callbacks cannot start another mutation after partial close.
            await model.restore(project)
            let calls = await service.mutationCalls
            XCTAssertEqual(calls, [deletes ? "delete" : "archive"])
        }
    }

    @MainActor
    func testHelpIsFrozenToSevenOfflineSearchableSections() {
        let help = HelpModel()
        XCTAssertEqual(help.sections.count, 7)
        help.query = "OCR"
        XCTAssertFalse(help.results.isEmpty)
        // Structured help search includes steps, tips, and FAQs as well as the
        // legacy body fields retained for bundle compatibility.
        XCTAssertTrue(help.results.allSatisfy { $0.searchableText.contains { $0.contains("OCR") } })
    }

    @MainActor
    func testSettingsNavigationUsesTypedTargetsAndUniqueRequests() {
        let navigation = SettingsNavigationModel()
        navigation.navigate(to: .ocr, subregion: .paddleOCR)
        let first = navigation.pendingRequest
        navigation.navigate(to: .providers, providerID: "openrouter")
        let second = navigation.pendingRequest

        XCTAssertNotEqual(first?.id, second?.id)
        XCTAssertEqual(second?.category, .providers)
        XCTAssertEqual(second?.providerID, "openrouter")
        // Consuming an older request cannot clear a newer destination.
        if let first { navigation.consume(first) }
        XCTAssertEqual(navigation.pendingRequest?.id, second?.id)
        if let second { navigation.consume(second) }
        XCTAssertNil(navigation.pendingRequest)
    }

    @MainActor
    func testCSVModelAcceptsFarRowEditWithoutEagerViewState() async {
        let service = WorkspaceFake(rowCount: 10_000)
        let model = ResolveCSVModel(service: service)
        await model.importData(Data(), filename: "10k.csv")
        let revision = model.revision

        model.receive(CSVCellCommit(
            tableID: model.tableID,
            rowID: 9_999,
            columnID: 1,
            revision: revision,
            value: "中文 IME 🎬"
        ))

        XCTAssertEqual(model.table?.rows[9_999][1], "中文 IME 🎬")
        XCTAssertEqual(model.table?.rows.count, 10_000)
    }

    func testCSVKeyboardNavigationUsesGridOrderAndBounds() {
        XCTAssertEqual(
            CSVKeyboardNavigation.destination(row: 0, column: 1, rows: 2, columns: 3, movement: .next)?.row,
            0
        )
        XCTAssertEqual(
            CSVKeyboardNavigation.destination(row: 1, column: 0, rows: 2, columns: 3, movement: .previous)?.column,
            2
        )
        XCTAssertEqual(
            CSVKeyboardNavigation.destination(row: 1, column: 1, rows: 2, columns: 3, movement: .firstColumn)?.column,
            0
        )
        XCTAssertNil(CSVKeyboardNavigation.destination(row: 1, column: 2, rows: 2, columns: 3, movement: .next))
        XCTAssertNil(CSVKeyboardNavigation.destination(row: 0, column: 0, rows: 2, columns: 3, movement: .up))
        XCTAssertEqual(CSVKeyboardNavigation.validSelection(IndexSet([0, 2, 9]), rows: 3), IndexSet([0, 2]))
        XCTAssertTrue(CSVKeyboardNavigation.validSelection(IndexSet([0]), rows: 0).isEmpty)
    }

    func testCSVKeyboardSelectorsPreserveIMEAndNativeClipboardRouting() {
        XCTAssertEqual(
            CSVKeyboardNavigation.action(for: #selector(NSResponder.insertTab(_:)), hasMarkedText: false),
            .move(.next)
        )
        XCTAssertEqual(
            CSVKeyboardNavigation.action(for: #selector(NSResponder.insertBacktab(_:)), hasMarkedText: false),
            .move(.previous)
        )
        XCTAssertEqual(
            CSVKeyboardNavigation.action(for: #selector(NSResponder.moveToBeginningOfLine(_:)), hasMarkedText: false),
            .move(.firstColumn)
        )
        XCTAssertEqual(
            CSVKeyboardNavigation.action(for: #selector(NSResponder.moveToEndOfLine(_:)), hasMarkedText: false),
            .move(.lastColumn)
        )
        XCTAssertEqual(
            CSVKeyboardNavigation.action(for: #selector(NSResponder.insertNewline(_:)), hasMarkedText: true),
            .consumeComposition
        )
        XCTAssertEqual(
            CSVKeyboardNavigation.action(for: #selector(NSResponder.cancelOperation(_:)), hasMarkedText: true),
            .consumeComposition
        )
        XCTAssertEqual(
            CSVKeyboardNavigation.action(for: #selector(NSText.copy(_:)), hasMarkedText: true),
            .native
        )
        XCTAssertEqual(
            CSVKeyboardNavigation.action(for: #selector(NSText.paste(_:)), hasMarkedText: true),
            .native
        )

        let table = SM08FixtureFactory.resolveCSV()
        XCTAssertEqual(table.rows.count, 10_000)
        XCTAssertEqual(table.rows[42][0], table.rows[43][0], "scale fixture must retain duplicate filenames")
        XCTAssertTrue(table.rows[0][1].contains("中文 IME 🎬"))
        XCTAssertTrue(table.rows[1][1].isEmpty)
        XCTAssertGreaterThan(table.rows[2][1].utf16.count, 400)
        XCTAssertEqual(Set(table.rows.prefix(3).map { $0[5] }), Set(["好", "保", ""]))
    }

    func testFocusedNewTaskRequiresVisibleWorkspaceRoute() {
        XCTAssertTrue(FocusedActionAvailability.permitsNewTask(route: .workspace, projectID: "project-a"))
        for route in SidebarDestination.allCases where route != .workspace {
            XCTAssertFalse(FocusedActionAvailability.permitsNewTask(route: route, projectID: "project-a"))
        }
        XCTAssertFalse(FocusedActionAvailability.permitsNewTask(route: .workspace, projectID: nil))
    }

    func testRecognitionOptionRestorationNeverSubstitutesUnavailableValues() {
        let restored = RecognitionOptionSelection.restored(
            task: TaskData(provider: "removed-provider", model: "retired-model"),
            project: ProjectSettings(providerId: "project-provider", modelId: "project-model")
        )
        XCTAssertEqual(restored.providerID, "removed-provider")
        XCTAssertEqual(restored.modelID, "retired-model")

        let emptyTask = RecognitionOptionSelection.restored(
            task: TaskData(),
            project: ProjectSettings()
        )
        XCTAssertEqual(emptyTask.providerID, "")
        XCTAssertEqual(emptyTask.modelID, "")

        let explicitlyChanged = RecognitionOptionSelection.selectingProvider(
            "custom-test",
            currentModelID: "retired-model",
            availableModels: [ModelData(
                id: "vision-test",
                label: "Vision Test",
                description: "offline fixture",
                providers: ["custom-test"],
                verifiedAvailable: true,
                capabilityStatus: .verified
            )]
        )
        XCTAssertEqual(explicitlyChanged.providerID, "custom-test")
        XCTAssertEqual(explicitlyChanged.modelID, "")
    }

    @MainActor
    func testSettingsRevisionAndRecognitionReloadRejectLateOptionProjection() async {
        func projection(providerID: String, modelID: String) -> GlobalSettingsProjection {
            let model = ModelData(
                id: modelID,
                label: modelID,
                description: "offline fixture",
                providers: [providerID],
                verifiedAvailable: true,
                capabilityStatus: .verified
            )
            return GlobalSettingsProjection(
                values: .init(),
                customProviders: [],
                providers: [.init(id: providerID, label: providerID, configured: true)],
                models: [model],
                configuredCredentialProviderIDs: [],
                visionAvailable: true,
                paddleAvailable: false,
                runtime: .init(
                    resolvedSettingCount: 0,
                    globalConfigVersion: 1,
                    environmentFileLoaded: false
                )
            )
        }

        let staleGate = SM08TestGate()
        let service = GlobalSettingsFake(
            globalSettingsResponses: [
                projection(providerID: "stale-provider", modelID: "stale-model"),
                projection(providerID: "current-provider", modelID: "current-model"),
            ],
            globalSettingsGates: [staleGate, nil]
        )
        let recognition = RecognitionModel(service: WorkspaceFake(rowCount: 0), settings: service)
        let staleLoad = Task { await recognition.loadOptions() }
        await staleGate.entered()
        await recognition.loadOptions()
        XCTAssertEqual(recognition.providers.map(\.id), ["current-provider"])
        XCTAssertEqual(recognition.models.map(\.id), ["current-model"])
        await staleGate.release()
        await staleLoad.value
        XCTAssertEqual(recognition.providers.map(\.id), ["current-provider"])
        XCTAssertEqual(recognition.models.map(\.id), ["current-model"])

        let sharedSettings = GlobalSettingsModel(service: GlobalSettingsFake())
        XCTAssertEqual(sharedSettings.revision, 0)
        await sharedSettings.load()
        XCTAssertEqual(sharedSettings.revision, 1)
        await sharedSettings.refresh()
        XCTAssertEqual(sharedSettings.revision, 2)
    }

    @MainActor
    func testRecognitionCancellationBlocksNewLocalOperationUntilServiceDrain() async {
        let localGate = SM08TestGate()
        let cancelGate = SM08TestGate()
        let service = WorkspaceFake(
            rowCount: 0,
            localRecordsGate: localGate,
            cancelRecognitionGate: cancelGate
        )
        let model = RecognitionModel(service: service, settings: GlobalSettingsFake())
        model.importSlateCSV(Data(), filename: "slate.csv", projectID: "project-a", flush: {})
        for _ in 0..<50 where model.slateCSVRecords.isEmpty { await Task.yield() }
        XCTAssertFalse(model.slateCSVRecords.isEmpty)

        model.generateLocalRecords(flush: {}, commit: { _, _ in })
        await localGate.entered()
        let firstID = model.operationID
        model.cancel()
        await cancelGate.entered()
        await localGate.release()
        for _ in 0..<50 { await Task.yield() }

        // The worker has observed cancellation, but service cancellation still
        // owns the lifecycle barrier; no replacement operation may enter. The
        // finished operation has released its identity and written its
        // terminal state — admission stays closed regardless.
        model.generateLocalRecords(flush: {}, commit: { _, _ in })
        for _ in 0..<20 { await Task.yield() }
        let blockedCount = await service.localRecordsCount
        XCTAssertEqual(blockedCount, 1)
        XCTAssertNil(model.operationID, "被取消的操作结束后应释放 operationID")
        guard case .canceled = model.operation else { return XCTFail("应保持取消终态：\(model.operation)") }
        _ = firstID

        await cancelGate.release()
        await model.drain()
        model.generateLocalRecords(flush: {}, commit: { _, _ in })
        for _ in 0..<50 {
            if await service.localRecordsCount >= 2 { break }
            await Task.yield()
        }
        let restartedCount = await service.localRecordsCount
        XCTAssertEqual(restartedCount, 2)
    }

    func testRecognitionCancellationTicketInvalidatesOnlyQueuedProject() async {
        var ledger = RecognitionCancellationLedger()
        let firstProject = ledger.ticket(for: "project-a")
        let secondProject = ledger.ticket(for: "project-b")

        ledger.cancel(projectID: "project-a")

        XCTAssertFalse(ledger.permits(firstProject, for: "project-a"))
        XCTAssertTrue(ledger.permits(secondProject, for: "project-b"))
        XCTAssertTrue(ledger.permits(ledger.ticket(for: "project-a"), for: "project-a"))

        let admissionGate = SM08TestGate()
        let currentLedger = ledger
        let canceledCaller = Task {
            await admissionGate.wait()
            try currentLedger.requirePermit(
                currentLedger.ticket(for: "project-a"),
                for: "project-a"
            )
        }
        await admissionGate.entered()
        canceledCaller.cancel()
        await admissionGate.release()
        do {
            try await canceledCaller.value
            XCTFail("an already-canceled caller must not capture a fresh ticket and start recognition")
        } catch let error as SlateSyncError {
            XCTAssertEqual(error.code, RecognitionFailure.canceled.code)
        } catch {
            XCTFail("unexpected cancellation error: \(error)")
        }
    }

    func testLocalLogStoreUsesPermissionsFiltersAndReadClamp() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "SM08Logs-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LocalLogStore(directory: root, now: { Date(timeIntervalSince1970: 1_700_000_000) })
        await store.append(ProductLogEntry(
            timestamp: Date(timeIntervalSince1970: 1_700_000_000),
            severity: .warning,
            category: "recognition",
            event: "retry",
            message: "已脱敏事件"
        ))

        let entries = await store.read(limit: 9_999, severities: [.warning], category: "recognition")
        XCTAssertEqual(entries.map(\.message), ["已脱敏事件"])
        let directoryMode = try FileManager.default.attributesOfItem(atPath: root.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(directoryMode?.intValue, 0o700)
        let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).first)
        let fileMode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(fileMode?.intValue, 0o600)
    }

    func testPaddleInstallerUsesPinnedOfflineStagesAndSanitizedEnvironment() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "SM08Paddle-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let requirements = try XCTUnwrap(Bundle.module.url(
            forResource: "sm08-requirements-ocr",
            withExtension: "txt"
        ))
        let runner = PaddleInstallerFakeRunner()
        let installer = PaddleOCRInstallerService(
            userDataRoot: root,
            requirementsURL: requirements,
            runner: runner
        )
        let progress = ProgressProbe()

        let result = try await installer.install { value in
            progress.append(value)
        }

        let values = progress.values
        let commands = await runner.commands
        XCTAssertEqual(values.map(\.stage), [.detectPython, .createEnvironment, .installDependencies, .verify, .completed])
        XCTAssertEqual(values.map(\.percent), [5, 20, 35, 90, 100])
        XCTAssertEqual(result.paddleVersion, "3.3.1")
        XCTAssertEqual(result.paddleOcrVersion, "3.7.0")
        XCTAssertTrue(commands.contains { $0.arguments.suffix(2) == ["-r", requirements.path] })
        XCTAssertTrue(commands.allSatisfy { $0.timeout == .seconds(30 * 60) })
        XCTAssertTrue(commands.allSatisfy { $0.environment["OPENAI_API_KEY"] == nil })
        XCTAssertTrue(commands.allSatisfy { $0.environment["PIP_INDEX_URL"] == nil })
        XCTAssertTrue(commands.allSatisfy { $0.environment["PIP_EXTRA_INDEX_URL"] == nil })
        XCTAssertTrue(commands.allSatisfy { $0.environment["HOME"] == root.appending(path: "paddle-install-home").path })
        XCTAssertTrue(commands.allSatisfy { $0.environment["PIP_CONFIG_FILE"] == "/dev/null" })
        XCTAssertTrue(commands.allSatisfy { $0.environment["PYTHONNOUSERSITE"] == "1" })
        XCTAssertTrue(commands.allSatisfy { $0.environment["PIP_DISABLE_PIP_VERSION_CHECK"] == "1" })
    }

    func testPaddleInstallerRejectsManagedDirectorySymlinkWithoutInstalling() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "SM08PaddleSymlink-\(UUID().uuidString)", directoryHint: .isDirectory)
        let outside = FileManager.default.temporaryDirectory
            .appending(path: "SM08PaddleOutside-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: outside)
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: root.appending(path: "paddleocr-venv"),
            withDestinationURL: outside
        )
        let requirements = try XCTUnwrap(Bundle.module.url(
            forResource: "sm08-requirements-ocr",
            withExtension: "txt"
        ))
        let runner = PaddleInstallerFakeRunner()
        let installer = PaddleOCRInstallerService(userDataRoot: root, requirementsURL: requirements, runner: runner)

        do {
            _ = try await installer.install { _ in }
            XCTFail("符号链接必须被拒绝")
        } catch let error as SlateSyncError {
            XCTAssertEqual(error.code, "PADDLEOCR_INSTALL_PATH_INVALID")
        }
        let commands = await runner.commands
        XCTAssertEqual(commands.count, 1, "只允许执行本地 Python 版本检查")
    }

    func testPaddleInstallerCancelAndDrainWaitsForInjectedRunner() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "SM08PaddleCancel-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let requirements = try XCTUnwrap(Bundle.module.url(
            forResource: "sm08-requirements-ocr",
            withExtension: "txt"
        ))
        let runner = BlockingPaddleInstallerFakeRunner()
        let installer = PaddleOCRInstallerService(userDataRoot: root, requirementsURL: requirements, runner: runner)
        let installation = Task { try await installer.install { _ in } }
        for _ in 0..<100 where !(await runner.isRunning) { await Task.yield() }

        await installer.cancelAndDrain()

        do {
            _ = try await installation.value
            XCTFail("取消的安装不应成功")
        } catch let error as SlateSyncError {
            XCTAssertEqual(error.code, "PADDLEOCR_INSTALL_CANCELED")
        }
        let isRunning = await runner.isRunning
        XCTAssertFalse(isRunning)
    }

    @MainActor
    func testRouteBarrierKeepsWorkspaceAndDraftWhenAutosaveFails() async {
        let service = WorkspaceFake(rowCount: 0, saveFailuresRemaining: 1)
        let workspace = WorkspaceModel(service: service)
        let session = AppSessionModel(workspace: workspace)
        let project = ProjectSummary(
            id: "p1",
            name: "片场 A",
            relativePath: "projects/p1",
            createdAt: "2026-09-05T00:00:00Z",
            updatedAt: "2026-09-05T00:00:00Z"
        )

        await session.openProject(project)
        workspace.customPrompt = "不能丢失的草稿"
        await session.navigate(to: .logs)

        XCTAssertEqual(session.route, .workspace)
        XCTAssertEqual(workspace.customPrompt, "不能丢失的草稿")
        XCTAssertEqual(session.navigationError?.code, "TEST_WRITE")
    }

    @MainActor
    func testConcurrentTerminationRequestsJoinOneLifecycleDrain() async {
        let lifecycle = LifecycleProbe()
        let termination = TerminationCoordinator(lifecycle: lifecycle)

        async let first = termination.requestTermination()
        async let second = termination.requestTermination()
        let results = await [first, second]
        let drainCount = await lifecycle.drainCount

        XCTAssertEqual(results, [true, true])
        XCTAssertEqual(drainCount, 1)
        XCTAssertFalse(termination.isDraining)
    }

    @MainActor
    func testTerminationFailureDismissalClearsItsOwnErrorOwner() {
        let termination = TerminationCoordinator(lifecycle: LifecycleProbe())
        termination.reportCloseFailure(SlateSyncError(
            code: "EDIT_COMPOSITION",
            message: "请先完成当前文字输入"
        ))

        XCTAssertEqual(termination.error?.code, "EDIT_COMPOSITION")
        termination.clearError()
        XCTAssertNil(termination.error)
    }

    @MainActor
    func testSettingsDiscoveryAndProbeUseOfflineFacadeProjection() async {
        let service = GlobalSettingsFake()
        let model = GlobalSettingsModel(service: service)
        await model.load()
        let revisionBeforeDiscovery = model.revision
        await model.discover(providerID: "custom-test")
        // Existing workspaces observe this token to refresh their model picker.
        XCTAssertGreaterThan(model.revision, revisionBeforeDiscovery)
        XCTAssertEqual(model.discoveryResults["custom-test"]?.models.map(\.id), ["vision-test"])
        await model.probe(providerID: "custom-test", modelIDs: ["vision-test"])
        let discoveryCount = await service.discoveryCount
        let probeCount = await service.probeCount

        XCTAssertEqual(model.probeProgress["custom-test"]?.percent, 100)
        XCTAssertEqual(discoveryCount, 1)
        XCTAssertEqual(probeCount, 1)
        if case .succeeded = model.providerOperations["custom-test"] {} else {
            XCTFail("能力验证应当进入终态")
        }
    }

    @MainActor
    func testSettingsAndInstallerProgressCannotRegressAfterActorHop() async {
        let service = GlobalSettingsFake()
        let settings = GlobalSettingsModel(service: service)
        await settings.probe(providerID: "custom-test", modelIDs: ["vision-test"])
        XCTAssertEqual(settings.probeProgress["custom-test"]?.completed, 1)
        XCTAssertEqual(settings.probeProgress["custom-test"]?.percent, 100)

        let installer = PaddleInstallerModel(service: service)
        installer.install()
        await installer.drain()
        XCTAssertEqual(installer.progress?.stage, .completed)
        XCTAssertEqual(installer.progress?.percent, 100)
        if case .succeeded = installer.operation {} else {
            XCTFail("安装完成后不应被迟到的早期进度覆盖")
        }
    }

    @MainActor
    func testSettingsCancellationTasksJoinApplicationDrain() async {
        let probeGate = SM08TestGate()
        let providerCancelGate = SM08FirstCallGate()
        let service = GlobalSettingsFake(
            providerProbeGate: probeGate,
            providerCancelGate: providerCancelGate
        )
        let settings = GlobalSettingsModel(service: service)
        let probe = Task { await settings.probe(providerID: "custom-test", modelIDs: ["vision-test"]) }
        await probeGate.entered()
        let cancelProbe = Task { await settings.cancelProbe(providerID: "custom-test") }
        await providerCancelGate.entered()
        var settingsDrained = false
        let settingsDrain = Task { await settings.drain(); settingsDrained = true }
        for _ in 0..<20 { await Task.yield() }
        XCTAssertFalse(settingsDrained)
        await probeGate.release()
        _ = await probe.value
        for _ in 0..<20 { await Task.yield() }
        XCTAssertFalse(settingsDrained, "drain must join the first explicit cancellation task")
        await providerCancelGate.release()
        await cancelProbe.value
        await settingsDrain.value
        XCTAssertTrue(settingsDrained)

        let supersededProbeGate = SM08TestGate()
        let supersededCancelGate = SM08FirstCallGate()
        let supersededService = GlobalSettingsFake(
            providerProbeGate: supersededProbeGate,
            providerCancelGate: supersededCancelGate
        )
        let supersededSettings = GlobalSettingsModel(service: supersededService)
        let supersededProbe = Task {
            await supersededSettings.probe(
                providerID: "custom-test",
                modelIDs: ["vision-test"]
            )
        }
        await supersededProbeGate.entered()
        let supersededCancel = Task {
            await supersededSettings.cancelProbe(providerID: "custom-test")
        }
        await supersededCancelGate.entered()
        // Removing the provider uses the second, non-blocking service cancel
        // and clears its UI state while the first cancellation is still late.
        await supersededSettings.removeCustomProvider(id: "custom-test")
        XCTAssertNil(supersededSettings.providerOperations["custom-test"])
        await supersededCancelGate.release()
        await supersededCancel.value
        XCTAssertNil(
            supersededSettings.providerOperations["custom-test"],
            "a superseded cancellation must not recreate removed provider state"
        )
        await supersededProbeGate.release()
        _ = await supersededProbe.value

        let installGate = SM08TestGate()
        let installerCancelGate = SM08TestGate()
        let installerService = GlobalSettingsFake(
            paddleInstallGate: installGate,
            paddleCancelGate: installerCancelGate
        )
        let installer = PaddleInstallerModel(service: installerService)
        installer.install()
        await installGate.entered()
        installer.cancel()
        await installerCancelGate.entered()
        var installerDrained = false
        let installerDrain = Task { await installer.drain(); installerDrained = true }
        for _ in 0..<20 { await Task.yield() }
        XCTAssertFalse(installerDrained)
        await installerCancelGate.release()
        for _ in 0..<20 { await Task.yield() }
        XCTAssertFalse(installerDrained, "drain must still own the suspended installation")
        await installGate.release()
        await installerDrain.value
        XCTAssertTrue(installerDrained)
    }

    @MainActor
    func testResultEditIsCanonicalAndFlushJoinsPendingCommit() async throws {
        let workspaceService = WorkspaceFake(rowCount: 0)
        let workspace = WorkspaceModel(service: workspaceService)
        try await workspace.activate(projectID: "p1")
        let recognition = RecognitionModel(service: workspaceService, settings: GlobalSettingsFake())
        recognition.load(task: TaskData(editedRecords: [
            PersistedRecognitionRecord(
                id: "record-1",
                scene: "12",
                takeStatus: .passed,
                description: "初稿"
            )
        ]))

        recognition.update(recordID: "record-1", path: \.description, value: "中文 IME 校对") {
            workspace.stageEditedRecords($0)
        }
        try await workspace.flush()

        let saved = await workspaceService.savedEditedRecords
        XCTAssertEqual(saved.last?.first?.description, "中文 IME 校对")
        XCTAssertEqual(saved.last?.first?.takeStatus, .passed)
    }

    @MainActor
    func testTaskSearchProjectionRefreshesAcrossReloadAndSelection() async throws {
        let workspace = WorkspaceModel(service: WorkspaceFake(rowCount: 0, taskCount: 1_000))
        try await workspace.activate(projectID: "p1")
        XCTAssertEqual(workspace.selectableTasks.count, 1_000)
        workspace.searchText = " 场记单 42.PDF \n"
        XCTAssertEqual(workspace.filteredTasks.count, 10)
        let expected = workspace.filteredTasks
        try await workspace.selectTask("t42")
        XCTAssertEqual(workspace.filteredTasks, expected)
        try await workspace.reloadTasks()
        XCTAssertEqual(workspace.filteredTasks, expected)
        workspace.searchText = "no matches"
        XCTAssertTrue(workspace.selectableTasks.isEmpty)
        workspace.searchText = "  "
        XCTAssertEqual(workspace.filteredTasks.count, 1_000)
        // Search remains valid when a project activation republishes the list.
        workspace.searchText = "t999"
        try await workspace.activate(projectID: "p2")
        XCTAssertEqual(workspace.selectableTasks.compactMap(\.id), ["t999"])
    }

    @MainActor
    func testMixedResultAndPromptEditsPersistTheLatestCompleteSnapshot() async throws {
        let service = WorkspaceFake(rowCount: 0)
        let workspace = WorkspaceModel(service: service)
        try await workspace.activate(projectID: "p1")
        // Regression: the old result timer enqueued its captured full task
        // after the newer prompt enqueue and silently restored the old prompt.
        workspace.stageEditedRecords([.init(id: "r1", description: "已校对")])
        workspace.customPrompt = "最新提示词"
        try await workspace.flush()
        let saved = await service.savedTasks
        XCTAssertEqual(saved.last?.customPrompt, "最新提示词")
        XCTAssertEqual(saved.last?.editedRecords?.first?.description, "已校对")
        XCTAssertEqual(saved.last?.id, "t1")
    }

    @MainActor
    func testRecognitionOptionsPersistAndRestoreThroughTaskSnapshot() async throws {
        let service = WorkspaceFake(rowCount: 0)
        let workspace = WorkspaceModel(service: service)
        try await workspace.activate(projectID: "p1")

        workspace.stageRecognitionOptions(
            providerID: "openai",
            modelID: "gpt-vision",
            accuracyMode: .standard,
            scenarioID: "scenario-1"
        )
        try await workspace.flush()

        let savedTasks = await service.savedTasks
        let saved = try XCTUnwrap(savedTasks.last)
        XCTAssertEqual(saved.provider, "openai")
        XCTAssertEqual(saved.model, "gpt-vision")
        XCTAssertEqual(saved.accuracyMode, .standard)
        XCTAssertEqual(saved.scenarioId, "scenario-1")

        // A fresh window reloads the task from the fake's persisted snapshot;
        // this is the same boundary used by the production ProjectRuntime.
        let reopened = WorkspaceModel(service: service)
        try await reopened.activate(projectID: "p1")
        XCTAssertEqual(reopened.selectedTask?.provider, "openai")
        XCTAssertEqual(reopened.selectedTask?.model, "gpt-vision")
        XCTAssertEqual(reopened.selectedTask?.accuracyMode, .standard)
        XCTAssertEqual(reopened.selectedTask?.scenarioId, "scenario-1")
    }

    @MainActor
    func testCloseJoinsPendingEnqueueBeforeClosingWriter() async throws {
        let service = WorkspaceFake(rowCount: 0)
        let workspace = WorkspaceModel(service: service)
        try await workspace.activate(projectID: "p1")
        workspace.stageEditedRecords([.init(id: "r1", description: "关闭前的最后一笔")])
        try await workspace.close()
        let saved = await service.savedTasks
        XCTAssertEqual(saved.last?.editedRecords?.first?.description, "关闭前的最后一笔")
    }

    @MainActor
    func testReopeningSameProjectDoesNotDiscardFailedDraft() async throws {
        let service = WorkspaceFake(rowCount: 0, saveFailuresRemaining: 1)
        let workspace = WorkspaceModel(service: service)
        try await workspace.activate(projectID: "p1")
        workspace.customPrompt = "重开项目也应保留"
        do {
            try await workspace.activate(projectID: "p1")
            XCTFail("同项目刷新必须经过保存屏障")
        } catch {
            XCTAssertEqual(workspace.customPrompt, "重开项目也应保留")
            XCTAssertEqual(workspace.projectID, "p1")
        }
    }

    @MainActor
    func testCSVCommitPersistsThroughWorkspaceAndRejectsPreviousTable() async throws {
        let service = WorkspaceFake(rowCount: 10_000)
        let workspace = WorkspaceModel(service: service)
        try await workspace.activate(projectID: "p1")
        let csv = ResolveCSVModel(service: service)
        csv.onTableChange = { [weak workspace] in workspace?.stageCSV($0.table, filename: $0.filename, edits: $0.edits, rawBase64: $0.rawBase64) }
        await csv.importData(Data(), filename: "Resolve.csv")
        let old = CSVCellCommit(tableID: csv.tableID, rowID: 9_999, columnID: 1, revision: csv.revision, value: "保留末行")
        csv.receive(old)
        try await workspace.flush()
        let saved = await service.savedTasks
        XCTAssertEqual(saved.last?.resolveCsvTable?.rows[9_999][1], "保留末行")
        csv.reset()
        await csv.importData(Data(), filename: "new.csv")
        csv.receive(old)
        XCTAssertNotEqual(csv.table?.rows[9_999][1], "保留末行")
    }

    @MainActor
    func testMetadataMatchingUsesCanonicalResolveMaterialKeys() async throws {
        let service = WorkspaceFake(rowCount: 1)
        let csv = ResolveCSVModel(service: service)
        await csv.importData(Data(), filename: "Resolve.csv")
        let expectedKeys = try await csv.materialKeys()
        XCTAssertEqual(expectedKeys, ["A:1:1", "A:1:2"])

        let metadata = MetadataScanModel(service: service)
        let directory = URL(fileURLWithPath: "/private/tmp/sm08-metadata-fixture")
        metadata.scan(directory, expectedKeys: expectedKeys)
        for _ in 0..<100 where await service.metadataExpectedKeys.isEmpty { await Task.yield() }
        let passedKeys = await service.metadataExpectedKeys
        XCTAssertEqual(passedKeys, ["A:1:1", "A:1:2"])
        await metadata.drain()
    }

    @MainActor
    func testProjectOwnershipRejectsSecondWriterAndReleasesOnlyItsOwner() throws {
        let ownership = ProjectWindowOwnership()
        let first = UUID(), second = UUID()
        try ownership.acquire(projectID: "p1", windowID: first)
        try ownership.acquire(projectID: "p2", windowID: second)
        XCTAssertThrowsError(try ownership.acquire(projectID: "p1", windowID: second))
        ownership.release(projectID: "p1", windowID: second)
        XCTAssertThrowsError(try ownership.acquire(projectID: "p1", windowID: second))
        ownership.release(projectID: "p1", windowID: first)
        XCTAssertNoThrow(try ownership.acquire(projectID: "p1", windowID: second))
    }

    @MainActor
    func testCredentialRefreshRetainsUnrelatedSettingsDraft() async throws {
        let service = GlobalSettingsFake()
        let settings = GlobalSettingsModel(service: service)
        await settings.load()
        settings.setValue("45", for: .modelRequestTimeoutMS)
        try await settings.storeCredential("fake-test-only", providerID: "custom-test")
        await settings.load()
        XCTAssertEqual(settings.value(.modelRequestTimeoutMS), "45")
    }

    @MainActor
    func testInvalidSettingsNeverReachTolerantPersistence() async {
        // Timeout errors are translated to seconds in the editor; other limits use the domain error.
        for (key, input) in [(GlobalSettingKey.modelRequestTimeoutMS, "invalid-number"), (.modelPageConcurrency, "0")] {
            let service = GlobalSettingsFake()
            let settings = GlobalSettingsModel(service: service)
            await settings.load()
            settings.setValue(input, for: key)
            await settings.save()
            let saves = await service.saveCount
            XCTAssertEqual(saves, 0, key.rawValue)
            XCTAssertEqual(settings.value(key), input)
            guard case let .failed(error) = settings.operation else { return XCTFail("Accepted invalid \(key)") }
            XCTAssertEqual(error.code, "GLOBAL_CONFIG_INVALID")
        }
    }

    func testPrivacyIsEnforcedAtLogSinkAndReadBoundary() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "SM08Privacy-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LocalLogStore(directory: root)
        let secret = "unique-provider-token-123"
        await store.append(.init(timestamp: Date(), severity: .error, category: "Authorization: Bearer \(secret)", event: "sk-private-secret", message: "Authorization: Bearer \(secret); /Users/person/private.mov", operationID: secret))
        let entries = await store.read()
        let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).first)
        let raw = try String(contentsOf: file, encoding: .utf8)
        XCTAssertEqual(entries.count, 1)
        for forbidden in [secret, "sk-private-secret", "/Users/person"] { XCTAssertFalse(raw.contains(forbidden)) }
        let error = ProductPrivacy.error(SlateSyncError(code: "PROVIDER", message: secret, providerError: true))
        XCTAssertFalse(error.message.contains(secret))
        // A token need not have a recognizable provider prefix or punctuation.
        let arbitraryEvent = ProductPrivacy.log(.init(timestamp: Date(), severity: .error,
            category: "app", event: "privatecredential", message: "失败"))
        XCTAssertEqual(arbitraryEvent.event, "event")
    }

    func testPaddleInstallerRejectsNestedSymlinkBeforeVenvMutation() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "SM08Nested-\(UUID())")
        let outside = FileManager.default.temporaryDirectory.appending(path: "SM08Outside-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: outside) }
        let venv = root.appending(path: "paddleocr-venv")
        try FileManager.default.createDirectory(at: venv, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: venv.appending(path: "bin"), withDestinationURL: outside)
        let requirements = try XCTUnwrap(Bundle.module.url(forResource: "sm08-requirements-ocr", withExtension: "txt"))
        let runner = PaddleInstallerFakeRunner()
        let installer = PaddleOCRInstallerService(userDataRoot: root, requirementsURL: requirements, runner: runner)
        do { _ = try await installer.install { _ in }; XCTFail("嵌套路径越界必须失败") }
        catch let error as SlateSyncError { XCTAssertEqual(error.code, "PADDLEOCR_INSTALL_PATH_INVALID") }
        let commands = await runner.commands
        XCTAssertEqual(commands.count, 1)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty)
    }

    func testRealInstallerRunnerTimeoutReapsTERMResistantChild() async throws {
        try await assertRunnerReapsChild(cancel: false)
    }

    func testRealInstallerRunnerTaskCancellationReapsTERMResistantChild() async throws {
        try await assertRunnerReapsChild(cancel: true)
    }

    func testRealInstallerRunnerDrainsNoisyChildWithoutStarvingTimeout() async throws {
        try await assertRunnerReapsChild(cancel: false, noisy: true)
    }

    private func assertRunnerReapsChild(cancel: Bool, noisy: Bool = false) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "SM08Process-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let pidFile = root.appending(path: "child.pid")
        let runner = ProcessPaddleInstallerCommandRunner()
        // Only shell builtins execute: no network, dependencies, subprocesses,
        // production Python, or user files. TERM is ignored to exercise KILL.
        let task = Task {
            try await runner.run(executable: URL(fileURLWithPath: "/bin/sh"),
                arguments: ["-c", "trap '' TERM; echo $$ > child.pid; while :; do \(noisy ? "printf 'fixture-output\\n'" : ":"); done"],
                directory: root, environment: ["PATH": "/usr/bin:/bin"],
                timeout: cancel ? .seconds(20) : .milliseconds(100))
        }
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: pidFile.path) {
            try await Task.sleep(for: .milliseconds(10))
        }
        let pid = try XCTUnwrap(Int32(String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        if cancel { task.cancel() }
        do { _ = try await task.value; XCTFail("取消或超时不可返回成功") }
        catch let error as SlateSyncError {
            XCTAssertEqual(error.code, cancel ? "PADDLEOCR_INSTALL_CANCELED" : "PADDLEOCR_INSTALL_TIMEOUT")
        }
        XCTAssertEqual(Darwin.kill(pid, 0), -1, "返回前必须回收实际子进程")
        XCTAssertEqual(errno, ESRCH)
    }

    func testRealInstallerRunnerStopReapsSpawnedGrandchild() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "SM08Grandchild-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        // Only shell builtins and sleep run: no network, production Python, or
        // user files. The grandchild carries the managed-root signature the
        // way pip build-isolation pythons carry the venv path, and survives
        // TERM of the direct child — exactly the orphan shape the sweep owns.
        let grandchild = root.appending(path: "grandchild.sh")
        try "#!/bin/sh\nwhile :; do sleep 0.2; done\n".write(to: grandchild, atomically: true, encoding: .utf8)
        let child = root.appending(path: "child.sh")
        try "#!/bin/sh\n\"\(grandchild.path)\" &\nwait\n".write(to: child, atomically: true, encoding: .utf8)
        for script in [grandchild, child] {
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        }
        let signature = root.resolvingSymlinksInPath().path
        let runner = ProcessPaddleInstallerCommandRunner(targetRoot: signature)

        let task = Task {
            try await runner.run(executable: child, arguments: [], directory: root,
                environment: ["PATH": "/usr/bin:/bin"], timeout: .seconds(30))
        }
        // The grandchild must be alive before cancel so the witness is real.
        for _ in 0..<100 where Self.pids(matching: signature).count < 2 {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertGreaterThanOrEqual(Self.pids(matching: signature).count, 2, "子进程与孙进程必须都在运行")
        task.cancel()
        do { _ = try await task.value; XCTFail("取消不可返回成功") }
        catch let error as SlateSyncError {
            XCTAssertEqual(error.code, "PADDLEOCR_INSTALL_CANCELED")
        }
        // The reaped grandchild is not a Foundation child and cannot be
        // joined; poll until the whole signature set is gone. The final
        // assertion re-checks fresh, so an early empty poll cannot mask a
        // surviving orphan.
        for _ in 0..<25 where !Self.pids(matching: signature).isEmpty {
            try await Task.sleep(for: .milliseconds(200))
        }
        XCTAssertEqual(Self.pids(matching: signature), [], "发起停止后必须回收派生的孙进程")
    }

    private static func pids(matching signature: String) -> [String] {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        process.arguments = ["-f", signature]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return ["unavailable"] }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return [] }
        return String(decoding: data, as: UTF8.self)
            .split(whereSeparator: \.isNewline).map(String.init)
    }
}

/// The production progress callback is synchronous. A Mutex-backed collector
/// preserves callback order even when the surrounding suite runs in parallel;
/// unstructured actor-hop Tasks can legally enqueue those values out of order.
private final class ProgressProbe: Sendable {
    private let valuesStorage = Mutex<[PaddleOcrInstallProgress]>([])
    var values: [PaddleOcrInstallProgress] { valuesStorage.withLock { $0 } }
    func append(_ value: PaddleOcrInstallProgress) { valuesStorage.withLock { $0.append(value) } }
}

/// Reference ownership avoids mutating a captured local after the admission
/// closure has crossed Swift's concurrency checking boundary.
@MainActor private final class SM08InputAdmissionProbe {
    var recognitionRunning = true
}

private actor MutationBarrierProbe {
    private(set) var flushCount = 0

    func flush() throws {
        flushCount += 1
        throw SlateSyncError(code: "TEST_BARRIER", message: "注入保存失败", retryable: true)
    }
}

// Explicit fixture capabilities match the production model constructors.
private actor ProjectLibraryFake: ProjectLibraryWorkflowServing , ProjectContextWorkflowServing {
    nonisolated let projectSummary = ProjectSummary(
        id: "project-1",
        name: "片场 A",
        relativePath: "projects/project-1",
        createdAt: "2026-09-05T00:00:00Z",
        updatedAt: "2026-09-05T00:00:00Z"
    )
    private(set) var mutationCalls: [String] = []
    private var mutationFailure: SlateSyncError?
    func failMutations(_ failure: SlateSyncError) { mutationFailure = failure }
    private let refreshGate: SM08TestGate?
    private let projectCount: Int
    init(refreshGate: SM08TestGate? = nil, projectCount: Int = 1) { self.refreshGate = refreshGate; self.projectCount = projectCount }

    func projectLibrary() async throws -> ProjectLibraryProjection {
        if !mutationCalls.isEmpty { await refreshGate?.wait() }
        return ProjectLibraryProjection(
            library: LibraryInfo(id: "library-1", name: "测试库", path: "/tmp/library"),
            active: (0..<projectCount).map { index in
                .init(id: "project-\(index)", name: "片场 \(index) 🎬", description: index.isMultiple(of: 3) ? "中文 长字段 场记拍摄说明" : "",
                      relativePath: "Projects/project-\(index)", createdAt: "2026-09-05T00:00:00Z", updatedAt: "2026-09-05T00:00:00Z")
            },
            archived: []
        )
    }

    func project(id: String) async throws -> ProjectData { ProjectData(summary: projectSummary) }
    func createProject(name: String, description: String) async throws -> ProjectData {
        mutationCalls.append("create")
        return ProjectData(summary: projectSummary)
    }
    func updateProject(id: String, name: String, description: String, settings: ProjectSettings) async throws -> ProjectData {
        mutationCalls.append("update")
        return ProjectData(summary: projectSummary, settings: settings)
    }
    func archiveProject(id: String) async throws -> ProjectData {
        mutationCalls.append("archive")
        if let mutationFailure { throw mutationFailure }
        return ProjectData(summary: projectSummary)
    }
    func restoreProject(id: String) async throws -> ProjectData {
        mutationCalls.append("restore")
        return ProjectData(summary: projectSummary)
    }
    func deleteProject(id: String) async throws {
        mutationCalls.append("delete")
        if let mutationFailure { throw mutationFailure }
    }
    func importProject(from packageURL: URL) async throws -> ProjectData {
        mutationCalls.append("import-project")
        return ProjectData(summary: projectSummary)
    }
    func exportProject(id: String, to packageURL: URL) async throws -> ProjectExportResult {
        mutationCalls.append("export-project")
        return .canceled
    }
    func exportLibrary(to packageURL: URL) async throws -> LibraryExportResult {
        mutationCalls.append("export-library")
        return .canceled
    }
    func importLibrary(from packageURL: URL) async throws -> LibraryImportResult {
        mutationCalls.append("import-library")
        return .canceled
    }
    func relocateLibrary(to parentDirectory: URL) async throws -> LibraryLocationResult {
        mutationCalls.append("relocate-library")
        return .canceled
    }
    func renameLibrary(to name: String) async throws -> LibraryRenameResult {
        mutationCalls.append("rename-library")
        return .canceled
    }
}

private actor PaddleInstallerFakeRunner: PaddleInstallerCommandRunning {
    struct Command: Sendable {
        let arguments: [String]
        let environment: [String: String]
        let timeout: Duration
    }
    private(set) var commands: [Command] = []

    func run(
        executable: URL,
        arguments: [String],
        directory: URL,
        environment: [String: String],
        timeout: Duration
    ) async throws -> PaddleInstallerCommandResult {
        commands.append(.init(arguments: arguments, environment: environment, timeout: timeout))
        if arguments.last == "--version" { return .init(stdout: "Python 3.12.1\n") }
        if arguments.contains("import paddle,paddleocr;print(paddle.__version__+'\\t'+paddleocr.__version__)") {
            return .init(stdout: "3.3.1\t3.7.0\n")
        }
        return .init()
    }

    func cancel() async {}
}

private actor BlockingPaddleInstallerFakeRunner: PaddleInstallerCommandRunning {
    private(set) var isRunning = false
    private var isCanceled = false

    func run(
        executable: URL,
        arguments: [String],
        directory: URL,
        environment: [String: String],
        timeout: Duration
    ) async throws -> PaddleInstallerCommandResult {
        isRunning = true
        defer { isRunning = false }
        while !isCanceled { try await Task.sleep(for: .milliseconds(5)) }
        throw SlateSyncError(code: "PADDLEOCR_INSTALL_CANCELED", message: "fake canceled")
    }

    func cancel() async { isCanceled = true }
}

private actor AutosaveProbe {
    private(set) var snapshots: [TaskData] = []
    private var failuresRemaining: Int
    init(failuresRemaining: Int = 0) { self.failuresRemaining = failuresRemaining }

    func write(projectID: String, taskID: String?, snapshot: TaskData) throws -> String {
        if failuresRemaining > 0 {
            failuresRemaining -= 1
            throw SlateSyncError(code: "TEST_WRITE", message: "注入写入失败", retryable: true)
        }
        snapshots.append(snapshot)
        return taskID ?? "generated"
    }
}

// Explicit fixture capabilities match the production model constructors.
private actor WorkspaceFake: WorkspaceWorkflowServing, LocalSlateWorkflowServing , ProjectContextWorkflowServing , ResolveExportWorkflowServing {
    let table: ResolveCSVTable
    private var saveFailuresRemaining: Int
    private let taskCount: Int
    private let decodeGate: SM08TestGate?
    private let loadGate: SM08TestGate?
    private let localRecordsGate: SM08TestGate?
    private let cancelRecognitionGate: SM08TestGate?
    private(set) var metadataScanCount = 0
    private(set) var metadataExpectedKeys: [String] = []
    private(set) var slateCSVDecodeCount = 0
    private(set) var localRecordsCount = 0
    private(set) var savedEditedRecords: [[PersistedRecognitionRecord]] = []
    private(set) var savedTasks: [TaskData] = []
    init(
        rowCount: Int,
        saveFailuresRemaining: Int = 0,
        decodeGate: SM08TestGate? = nil,
        taskCount: Int = 1,
        loadGate: SM08TestGate? = nil,
        localRecordsGate: SM08TestGate? = nil,
        cancelRecognitionGate: SM08TestGate? = nil
    ) {
        self.taskCount = taskCount
        self.decodeGate = decodeGate
        self.loadGate = loadGate
        self.localRecordsGate = localRecordsGate
        self.cancelRecognitionGate = cancelRecognitionGate
        self.saveFailuresRemaining = saveFailuresRemaining
        table = ResolveCSVTable(
            headers: ["文件名", "注释"],
            rows: (0..<rowCount).map { ["A\($0).mov", $0.isMultiple(of: 3) ? "保" : ""] },
            format: ResolveCSVFormat()
        )
    }
    func listTasks(projectID: String) async throws -> [TaskListItem] {
        (1...taskCount).map { .init(id: "t\($0)", filename: "场记单 \($0 % 100).pdf", recordCount: $0 % 30, status: "draft") }
    }
    func loadTask(projectID: String, taskID: String) async throws -> TaskData {
        await loadGate?.wait()
        if let saved = savedTasks.last(where: { $0.id == taskID }) { return saved }
        return TaskData(id: taskID, projectId: projectID, customPrompt: "")
    }
    func saveTask(projectID: String, taskID: String?, task: TaskData) async throws -> String {
        if saveFailuresRemaining > 0 {
            saveFailuresRemaining -= 1
            throw SlateSyncError(code: "TEST_WRITE", message: "注入写入失败", retryable: true)
        }
        if let editedRecords = task.editedRecords { savedEditedRecords.append(editedRecords) }
        savedTasks.append(task)
        return taskID ?? "generated"
    }
    func deleteTask(projectID: String, taskID: String) async throws {}
    func decodeResolveCSV(_ data: Data) async throws -> ResolveCSVTable { await decodeGate?.wait(); return table }
    func encodeResolveCSV(_ table: ResolveCSVTable) async throws -> Data { Data() }
    func resolveMaterialKeys(in table: ResolveCSVTable) async throws -> [String] {
        ["A:1:1", "A:1:2"]
    }
    func scanMetadata(directory: URL, options: SlateMetadataScanOptions) async throws -> ScanResult {
        metadataScanCount += 1
        metadataExpectedKeys = options.expectedKeys
        return ScanResult(metadata: [], warnings: [], stats: ScanStats(visitedDirectories: 0, prunedDirectories: 0, skippedDeepDirectories: 0, discoveredSlateFiles: 0, readSlateFiles: 0, learnedStructures: 0), missingKeys: [])
    }
    func decodeSlateCSV(_ data: Data) async throws -> [SlateCsvRecord] {
        slateCSVDecodeCount += 1
        return [.init(fileName: "A001C001.mov", scene: "1", shot: "1", take: "1")]
    }
    func localSlateRecords(_ records: [SlateCsvRecord]) async -> [PersistedRecognitionRecord] {
        localRecordsCount += 1
        await localRecordsGate?.wait()
        return records.map { .init(scene: $0.scene, shot: $0.shot, take: $0.take) }
    }
    func listScenarios(projectID: String) async throws -> [ScenarioSummary] { [] }
    func recognize(_ request: NativeRecognitionRequest) async throws -> RecognitionData { throw SlateSyncError(code: "TEST", message: "unused") }
    func recognitionProgress(projectID: String) async -> AsyncStream<RecognitionProgress> { AsyncStream { $0.finish() } }
    func cancelRecognition(projectID: String) async { await cancelRecognitionGate?.wait() }
    func closeProject(id: String) async throws {}
}

private actor LifecycleProbe: ProductLifecycleServing {
    private(set) var drainCount = 0
    func drain() async throws {
        drainCount += 1
        // Keep the first request suspended long enough for the second caller
        // to observe and join the coordinator's in-flight task.
        await Task.yield()
    }
}

private actor GlobalSettingsFake: GlobalSettingsWorkflowServing {
    private(set) var discoveryCount = 0
    private(set) var probeCount = 0
    private(set) var saveCount = 0
    private let credentialGate: SM08TestGate?
    private let providerProbeGate: SM08TestGate?
    private let providerCancelGate: SM08FirstCallGate?
    private let paddleInstallGate: SM08TestGate?
    private let paddleCancelGate: SM08TestGate?
    private let globalSettingsResponses: [GlobalSettingsProjection]
    private let globalSettingsGates: [SM08TestGate?]
    private var globalSettingsCall = 0
    init(
        credentialGate: SM08TestGate? = nil,
        providerProbeGate: SM08TestGate? = nil,
        providerCancelGate: SM08FirstCallGate? = nil,
        paddleInstallGate: SM08TestGate? = nil,
        paddleCancelGate: SM08TestGate? = nil,
        globalSettingsResponses: [GlobalSettingsProjection] = [],
        globalSettingsGates: [SM08TestGate?] = []
    ) {
        self.credentialGate = credentialGate
        self.providerProbeGate = providerProbeGate
        self.providerCancelGate = providerCancelGate
        self.paddleInstallGate = paddleInstallGate
        self.paddleCancelGate = paddleCancelGate
        self.globalSettingsResponses = globalSettingsResponses
        self.globalSettingsGates = globalSettingsGates
    }

    func globalSettings() async throws -> GlobalSettingsProjection {
        let index = globalSettingsCall
        globalSettingsCall += 1
        let response = globalSettingsResponses.indices.contains(index)
            ? globalSettingsResponses[index]
            : Self.projection
        let gate = globalSettingsGates.indices.contains(index) ? globalSettingsGates[index] : nil
        await gate?.wait()
        return response
    }
    func saveGlobalSettings(
        values: GlobalSettingValues,
        customProviders: [CustomProviderConfiguration]
    ) async throws -> GlobalSettingsProjection { saveCount += 1; return Self.projection }
    func setProviderCredential(_ value: String?, providerID: String) async throws { await credentialGate?.wait() }



    func discoverModels(providerID: String, forceRefresh: Bool) async throws -> ModelDiscoveryResult {
        discoveryCount += 1
        return ModelDiscoveryResult(
            provider: providerID,
            source: .api,
            refreshedAt: "2026-09-05T00:00:00Z",
            availableModelCount: 1,
            visionModelCount: 1,
            fixedModelCount: 0,
            models: [Self.model]
        )
    }

    func probeModels(
        providerID: String,
        modelIDs: [String],
        progress: @escaping @Sendable (ModelProbeProgress) -> Void
    ) async throws -> ModelProbeResult {
        probeCount += 1
        let result = ModelCapabilityProbeResult(
            supported: true,
            model: "vision-test",
            transport: .chatCompletions,
            checkedAt: "2026-09-05T00:00:00Z",
            message: "验证通过",
            capabilityStatus: .verified
        )
        progress(.init(providerId: providerID, model: "vision-test", completed: 1, total: 1, percent: 100, result: result))
        // Simulate a delayed earlier sample arriving after completion. The UI
        // projection must retain the newest monotonic value.
        progress(.init(providerId: providerID, model: "vision-test", completed: 0, total: 1, percent: 25))
        await Task.yield()
        await providerProbeGate?.wait()
        return .init(canceled: false, results: [result], completed: 1, total: 1)
    }

    func cancelModelProbe(providerID: String) async { await providerCancelGate?.waitFirst() }
    func installPaddleOCR(
        progress: @escaping @Sendable (PaddleOcrInstallProgress) -> Void
    ) async throws -> PaddleOcrInstallResult {
        progress(.init(stage: .completed, percent: 100, message: "安装完成"))
        progress(.init(stage: .detectPython, percent: 5, message: "迟到的环境检测"))
        await Task.yield()
        await paddleInstallGate?.wait()
        return .init(pythonPath: "/tmp/fake-python", setupCompleted: true, setupSkipped: false, paddleVersion: "3.3.1", paddleOcrVersion: "3.7.0")
    }
    func cancelPaddleOCRInstallation() async { await paddleCancelGate?.wait() }

    private nonisolated static let model = ModelData(
        id: "vision-test",
        label: "Vision Test",
        description: "offline fixture",
        providers: ["custom-test"],
        verifiedAvailable: true,
        capabilityStatus: .verified
    )
    private nonisolated static let projection = GlobalSettingsProjection(
        values: .init(),
        customProviders: [],
        providers: [.init(id: "custom-test", label: "Custom Test", configured: true)],
        models: [model],
        configuredCredentialProviderIDs: [],
        visionAvailable: true,
        paddleAvailable: false,
        runtime: .init(
            resolvedSettingCount: 0,
            globalConfigVersion: 1,
            environmentFileLoaded: false
        )
    )
}

/// Deterministic suspension proves barriers are joined; it deliberately does
/// not respond to cancellation, matching a parser or atomic write in flight.
private actor SM08TestGate {
    private var released = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var started = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        started = true
        startWaiters.forEach { $0.resume() }; startWaiters.removeAll()
        if !released { await withCheckedContinuation { waiters.append($0) } }
    }
    func entered() async {
        if !started { await withCheckedContinuation { startWaiters.append($0) } }
    }
    func release() {
        released = true
        waiters.forEach { $0.resume() }; waiters.removeAll()
    }
}

/// Only the first matching service call suspends. This prevents a drain's
/// defensive second cancellation from accidentally making an unowned first
/// cancellation look joined in lifecycle tests.
private actor SM08FirstCallGate {
    private let gate = SM08TestGate()
    private var calls = 0
    func waitFirst() async {
        calls += 1
        if calls == 1 { await gate.wait() }
    }
    func entered() async { await gate.entered() }
    func release() async { await gate.release() }
}

extension SM08OwnershipTests {
    @MainActor
    func testTerminationJoinsLibraryMutationBeforeClosingLifecycle() async throws {
        let gate = SM08TestGate()
        let service = LifecycleProbe()
        let termination = TerminationCoordinator(lifecycle: service)
        let mutation = Task { try await termination.performLibraryMutation { await gate.wait() } }
        await gate.entered()
        let quit = Task { await termination.requestTermination() }
        for _ in 0..<20 { await Task.yield() }
        let before = await service.drainCount
        XCTAssertEqual(before, 0)
        XCTAssertTrue(termination.isMutatingLibrary)
        await gate.release()
        try await mutation.value
        let result = await quit.value
        XCTAssertTrue(result)
        let after = await service.drainCount
        XCTAssertEqual(after, 1)
    }

    @MainActor
    func testLibraryMutationKeepsBarrierThroughCrossWindowReconciliation() async {
        let gate = SM08TestGate()
        let service = ProjectLibraryFake(refreshGate: gate)
        let termination = TerminationCoordinator(lifecycle: LifecycleProbe())
        let projects = ProjectLibraryModel(service: service)
        projects.mutationCoordinator = termination.performLibraryMutation
        var reconciled = false
        projects.didChangeLibrary = { _ in
            XCTAssertTrue(termination.isMutatingLibrary)
            reconciled = true
        }
        let archive = Task { await projects.archive(service.projectSummary) }
        await gate.entered()
        XCTAssertTrue(termination.isMutatingLibrary)
        XCTAssertFalse(reconciled)
        await gate.release()
        await archive.value
        XCTAssertTrue(reconciled)
        XCTAssertFalse(termination.isMutatingLibrary)
    }

    @MainActor
    func testCSVDrainJoinsDecoderAndRejectsLatePublication() async {
        let gate = SM08TestGate()
        let csv = ResolveCSVModel(service: WorkspaceFake(rowCount: 10_000, decodeGate: gate))
        var publications = 0
        csv.onTableChange = { _ in publications += 1 }
        let decode = Task { await csv.importData(Data(), filename: "large.csv") }
        await gate.entered()
        var drained = false
        let drain = Task { await csv.drain(); drained = true }
        for _ in 0..<20 { await Task.yield() }
        XCTAssertFalse(drained)
        await gate.release()
        await decode.value
        await drain.value
        XCTAssertEqual(publications, 0)
        XCTAssertNil(csv.table)
        XCTAssertEqual(csv.operation, .canceled)
    }

    @MainActor
    func testSettingsDrainWaitsForCredentialAcknowledgement() async throws {
        let gate = SM08TestGate()
        let settings = GlobalSettingsModel(service: GlobalSettingsFake(credentialGate: gate))
        let write = Task { try await settings.storeCredential("fixture-secret", providerID: "custom-test") }
        await gate.entered()
        var drained = false
        let drain = Task { await settings.drain(); drained = true }
        for _ in 0..<20 { await Task.yield() }
        XCTAssertFalse(drained)
        await gate.release()
        try await write.value
        await drain.value
        XCTAssertTrue(drained)
        do { try await settings.storeCredential("must-not-write", providerID: "custom-test"); XCTFail("Closed settings admitted a write") }
        catch { XCTAssertEqual((error as? SlateSyncError)?.code, "SETTINGS_CLOSING") }
    }

    @MainActor
    func testMetadataPersistsAndResetsWithTaskSelection() async throws {
        let service = WorkspaceFake(rowCount: 0)
        let workspace = WorkspaceModel(service: service)
        try await workspace.activate(projectID: "p1")
        let scan = ScanResult(metadata: [.init(sourceName: "A001.mov", clipName: "A001", materialKey: "A001", sensorFps: "24", shootDay: "1")],
            warnings: ["fixture warning"], stats: .init(visitedDirectories: 1, prunedDirectories: 0,
                skippedDeepDirectories: 0, discoveredSlateFiles: 1, readSlateFiles: 1, learnedStructures: 0), missingKeys: ["A002"])
        workspace.stageMetadata(scan, directoryName: "fixture")
        try await workspace.flush()
        let saved = await service.savedTasks.last
        XCTAssertEqual(saved?.slateMetadata?.first?.materialKey, "A001")
        XCTAssertEqual(saved?.missingMetadataKeys, ["A002"])
        let metadata = MetadataScanModel(service: service)
        metadata.load(task: saved)
        XCTAssertEqual(metadata.result?.metadata, scan.metadata)
        metadata.load(task: nil)
        XCTAssertNil(metadata.result)
        try await workspace.close()
    }

    @MainActor
    func testBundledHelpChineseHashAndNoResults() {
        let help = HelpModel()
        XCTAssertNil(help.resourceError)
        XCTAssertEqual(help.sections.count, 7)
        XCTAssertEqual(help.contentSHA256.count, 64)
        XCTAssertEqual(Set(help.sections.map(\.id)).count, 7)
        XCTAssertEqual(help.sections.map(\.id), ["quick-start", "projects", "recognition", "providers", "ocr", "resolve", "recovery"])
        XCTAssertTrue(help.sections.allSatisfy { !$0.steps.isEmpty })
        help.selection = "settings"
        XCTAssertEqual(help.selection, "providers")
        // Language acceptance is Chinese only under the Owner's scope update.
        XCTAssertEqual(help.title(help.sections[0]), "快速开始")
        help.query = "永久删除"
        XCTAssertEqual(help.results.map(\.id), ["projects"])
        help.query = "不存在的帮助条目734"
        XCTAssertTrue(help.results.isEmpty)
    }

    func testLogRetentionBadUTF8NewestFirstAndHardCap() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "sm08-logs-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = ISO8601DateFormatter().date(from: "2026-09-06T12:00:00Z")!
        let logs = LocalLogStore(directory: root, calendar: calendar, now: { now })
        for day in 0..<9 {
            await logs.append(.init(timestamp: now.addingTimeInterval(Double(-day * 86400)), severity: .info,
                category: "app", event: "started", message: "fixture day \(day)"))
        }
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        var lines = Data([0xff, 0xfe, 0x0a])
        for index in 0..<2100 {
            lines.append(try encoder.encode(ProductLogEntry(timestamp: now.addingTimeInterval(Double(index)),
                severity: index.isMultiple(of: 2) ? .info : .warning, category: "app", event: "completed", message: "fixture \(index)")))
            lines.append(10)
        }
        lines.append(Data("{partial".utf8))
        try lines.write(to: root.appending(path: "slatesync-2026-09-06.log"))
        let snapshot = await logs.readSnapshot(limit: 99999)
        XCTAssertEqual(snapshot.entries.count, 2000)
        XCTAssertEqual(snapshot.entries.first?.message, "fixture 2099")
        XCTAssertTrue(snapshot.degraded)
        XCTAssertEqual(snapshot.skippedLines, 2)
        let defaultResult = await logs.read()
        XCTAssertEqual(defaultResult.count, 500)
        let filtered = await logs.read(limit: 2000, severities: [.warning], category: "app")
        XCTAssertEqual(filtered.count, 1050)
        // Trigger rotation using today's event after planting older day files.
        await logs.append(.init(timestamp: now, severity: .info, category: "app", event: "completed", message: "rotate"))
        let names = try FileManager.default.contentsOfDirectory(atPath: root.path)
        XCTAssertEqual(names.filter { $0.hasSuffix(".log") }.count, 7)
        XCTAssertFalse(names.contains("slatesync-2026-08-30.log"))
    }
}

extension SM08OwnershipTests {
    func testLocalSlateCSVMatchesRetainedWorkerOracle() async throws {
        struct Oracle: Decodable {
            struct Case: Decodable { let input: String; let parsed: [SlateCsvRecord]?; let records: [PersistedRecognitionRecord]?; let error: String? }
            let cases: [Case]
        }
        let url = try XCTUnwrap(Bundle.module.url(forResource: "sm08-local-slate-oracle", withExtension: "json"))
        // The sealed worker fixtures remain the input corpus. The native
        // delivery contract additionally preserves identified empty takes,
        // filenames, free notes, multiline text, frame rates and dates.
        let legacy = try JSONDecoder().decode(Oracle.self, from: Data(contentsOf: url))
        let nativeURL = try XCTUnwrap(Bundle.module.url(forResource: "dit-local-slate-cases", withExtension: "json"))
        let oracle = try JSONDecoder().decode(Oracle.self, from: Data(contentsOf: nativeURL))
        XCTAssertEqual(oracle.cases.prefix(legacy.cases.count).map(\.input), legacy.cases.map(\.input))
        let workflow = SlateCSVWorkflow()
        for fixture in oracle.cases {
            do {
                let parsed = try await workflow.decode(Data(fixture.input.utf8))
                XCTAssertNil(fixture.error)
                XCTAssertEqual(parsed, fixture.parsed)
                let records = await workflow.records(parsed)
                XCTAssertEqual(records, fixture.records)
            } catch { XCTAssertNotNil(fixture.error, "Unexpected error: \(error)") }
        }
    }

    func testNativeRecognitionPatchPreservesMediaCSVAndMetadata() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "sm08-recognition-patch-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try ProjectLibraryStore(applicationSupportRoot: root)
        let project = try await library.createProject(name: "fixture", description: "")
        let runtime = ProjectRuntime(library: library)
        let task = TaskData(projectId: project.id, filename: "fixture.pdf", imageDataGroups: [["fixture-only"]],
            resolveCsvFilename: "fixture.csv", resolveCsvTable: .init(headers: ["File Name"], rows: [["A001C001.mov"]], format: .init()),
            slateMetadata: [.init(materialKey: "A:1:1")], customPrompt: "retained prompt")
        let id = try await runtime.saveTask(projectID: project.id, taskID: nil, payload: JSONEncoder().encode(task))
        let adapter = NativeRecognitionPersistence(runtime: runtime)
        let patch = TaskData(status: "completed", provider: "fixture-provider", model: "fixture-model",
            editedRecords: [.init(id: "record", scene: "1", shot: "2", take: "3")])
        _ = try await adapter.saveTask(projectID: project.id, taskID: id, payload: JSONEncoder().encode(patch))
        let saved = try JSONDecoder().decode(TaskData.self, from: await runtime.loadTask(projectID: project.id, taskID: id))
        XCTAssertEqual(saved.imageDataGroups, task.imageDataGroups)
        XCTAssertEqual(saved.resolveCsvTable, task.resolveCsvTable)
        XCTAssertEqual(saved.slateMetadata, task.slateMetadata)
        XCTAssertEqual(saved.customPrompt, task.customPrompt)
        XCTAssertEqual(saved.editedRecords, patch.editedRecords)
        XCTAssertEqual(saved.status, "completed")
        try await runtime.close()
        try await library.close()
    }

    func testRealSQLiteProjectAndTaskScaleLoad() async throws {
        let container = FileManager.default.temporaryDirectory
            .appending(path: "sm08-real-scale-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: container) }
        let libraryRoot = container.appending(path: "Scale.slatesync-library", directoryHint: .isDirectory)
        let library = try ProjectLibraryStore(libraryRoot: libraryRoot)
        _ = try await library.libraryInfo()

        // The permanent default row counts toward the 500-project fixture;
        // every task below is written through the real project SQLite runtime.
        for index in 1..<500 {
            _ = try await library.createProject(name: "规模项目 \(index)", description: "SM08 SQLite fixture")
        }
        let runtime = ProjectRuntime(library: library)
        let encoder = JSONEncoder()
        for index in 0..<1_000 {
            let taskID = "sm08-task-\(String(format: "%04d", index))"
            let payload = try encoder.encode(TaskData(
                projectId: ProjectLibraryStore.defaultProjectID,
                status: "draft",
                filename: "场记单 \(index).pdf"
            ))
            _ = try await runtime.saveTask(
                projectID: ProjectLibraryStore.defaultProjectID,
                taskID: taskID,
                payload: payload
            )
        }
        try await runtime.close()
        try await library.close()

        // Reopen both stores before measuring so the result exercises actual
        // SQLite bootstrap/list paths instead of the construction-time cache.
        let reopened = try ProjectLibraryStore(libraryRoot: libraryRoot)
        let taskRuntime = ProjectRuntime(library: reopened)
        func loadProjects() async throws -> Double {
            let start = ContinuousClock.now
            let projects = try await reopened.listProjects()
            XCTAssertEqual(projects.count, 500)
            return sm08Milliseconds(start.duration(to: .now))
        }
        func loadTasks() async throws -> Double {
            let start = ContinuousClock.now
            let tasks = try await taskRuntime.listTaskItems(projectID: ProjectLibraryStore.defaultProjectID)
            XCTAssertEqual(tasks.count, 1_000)
            return sm08Milliseconds(start.duration(to: .now))
        }

        _ = try await loadProjects()
        _ = try await loadTasks()
        var projectSamples: [Double] = []
        var taskSamples: [Double] = []
        for _ in 0..<5 {
            projectSamples.append(try await loadProjects())
            taskSamples.append(try await loadTasks())
        }
        if PerformancePolicy.enforcesTiming {
            XCTAssertLessThanOrEqual(projectSamples.max() ?? .infinity, 1_500)
            XCTAssertLessThanOrEqual(taskSamples.max() ?? .infinity, 900)
        }

        if let path = ProcessInfo.processInfo.environment["SLATESYNC_SM08_METRICS_DIR"] {
            let output: [String: Any] = [
                "schemaVersion": 1,
                "projects": 500,
                "tasks": 1_000,
                "warmups": 1,
                "samples": 5,
                "projectLoadMs": projectSamples,
                "taskLoadMs": taskSamples,
                "projectP95BudgetMs": 1_500,
                "taskP95BudgetMs": 900,
            ]
            let directory = URL(fileURLWithPath: path, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: output, options: [.sortedKeys, .prettyPrinted])
                .write(to: directory.appending(path: "real-sqlite-scale.json"))
        }
        try await taskRuntime.close()
        try await reopened.close()
    }
}


extension SM08OwnershipTests {
    @MainActor
    func testFiveSampleProjectAndTaskNativeListScale() async throws {
        var projectsMS: [Double] = [], tasksMS: [Double] = [], projectSelectionMS: [Double] = [], taskSelectionMS: [Double] = []
        var projectRows: [Int] = [], taskRows: [Int] = []
        let fixtureProjects = ProjectLibraryFake(projectCount: 500)
        let fixtureTasks = WorkspaceFake(rowCount: 0, taskCount: 1000)
        for sample in 0..<6 {
            let projects = ProjectLibraryModel(service: fixtureProjects)
            let start = ContinuousClock.now
            await projects.load()
            let library = SM08ListHarness(ProjectLibraryView(model: projects, onOpen: { _ in }))
            try await library.settle()
            let projectTime = sm08Milliseconds(start.duration(to: .now))
            let projectTable = try XCTUnwrap(library.table)
            XCTAssertEqual(projects.activeProjects.count, 500)
            XCTAssertGreaterThanOrEqual(projectTable.numberOfRows, 500)
            let selectStart = ContinuousClock.now
            projectTable.scrollRowToVisible(projectTable.numberOfRows - 1)
            projectTable.selectRowIndexes(IndexSet(integer: projectTable.numberOfRows - 1), byExtendingSelection: false)
            projectTable.layoutSubtreeIfNeeded(); projectTable.displayIfNeeded()
            let selectedTime = sm08Milliseconds(selectStart.duration(to: .now))
            let visibleProjects = projectTable.rows(in: projectTable.visibleRect).length
            XCTAssertLessThanOrEqual(visibleProjects, 80)
            library.close()
            let workspace = WorkspaceModel(service: fixtureTasks)
            let taskStart = ContinuousClock.now
            try await workspace.activate(projectID: "fixture")
            // Tasks are rows of the system sidebar since 2026-10-23.
            let tasks = SM08ListHarness(SidebarView(
                selection: .constant(.workspace), currentProjectName: "fixture", workspace: workspace))
            try await tasks.settle()
            let taskTime = sm08Milliseconds(taskStart.duration(to: .now))
            let taskTable = try XCTUnwrap(tasks.table)
            XCTAssertEqual(workspace.tasks.count, 1000)
            let taskSelectStart = ContinuousClock.now
            taskTable.scrollRowToVisible(taskTable.numberOfRows - 1)
            try await workspace.selectTask("t1000")
            taskTable.layoutSubtreeIfNeeded(); taskTable.displayIfNeeded()
            let taskSelectedTime = sm08Milliseconds(taskSelectStart.duration(to: .now))
            let visibleTasks = taskTable.rows(in: taskTable.visibleRect).length
            XCTAssertLessThanOrEqual(visibleTasks, 100)
            tasks.close()
            try await workspace.close()
            if sample > 0 {
                projectsMS.append(projectTime); tasksMS.append(taskTime)
                projectSelectionMS.append(selectedTime); taskSelectionMS.append(taskSelectedTime)
                projectRows.append(visibleProjects); taskRows.append(visibleTasks)
            }
        }
        if PerformancePolicy.enforcesTiming {
            XCTAssertLessThanOrEqual(projectsMS.max() ?? .infinity, 1500)
            XCTAssertLessThanOrEqual(tasksMS.max() ?? .infinity, 900)
            XCTAssertLessThanOrEqual(projectSelectionMS.max() ?? .infinity, 120)
            XCTAssertLessThanOrEqual(taskSelectionMS.max() ?? .infinity, 120)
        }
        if let path = ProcessInfo.processInfo.environment["SLATESYNC_SM08_METRICS_DIR"] {
            let projectFixture = try JSONEncoder().encode(await fixtureProjects.projectLibrary().active)
            let taskFixture = try JSONEncoder().encode(await fixtureTasks.listTasks(projectID: "fixture"))
            func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
            let output: [String: Any] = ["schemaVersion": 1, "samples": 5, "warmups": 1, "projects": 500, "tasks": 1000,
                "projectFixtureSHA256": digest(projectFixture), "taskFixtureSHA256": digest(taskFixture),
                "projectProjectionAndMountMs": projectsMS, "taskProjectionAndMountMs": tasksMS,
                "projectSelectionMs": projectSelectionMS, "taskSelectionMs": taskSelectionMS,
                "projectVisibleRows": projectRows, "taskVisibleRows": taskRows]
            let directory = URL(fileURLWithPath: path, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try projectFixture.write(to: directory.appending(path: "projects-500.json"))
            try taskFixture.write(to: directory.appending(path: "tasks-1000.json"))
            try JSONSerialization.data(withJSONObject: output, options: [.sortedKeys, .prettyPrinted])
                .write(to: directory.appending(path: "native-project-task-scale.json"))
        }
    }
}

private func sm08Milliseconds(_ duration: Duration) -> Double {
    Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
}

extension SM08OwnershipTests {
    // Suspended I/O makes opening feedback deterministic without timing sleeps.
    @MainActor
    func testProjectOpeningFeedbackDeduplicatesAndRemainsWindowOwned() async throws {
        let gate = SM08TestGate()
        let workspace = WorkspaceModel(service: WorkspaceFake(rowCount: 0, loadGate: gate))
        let session = AppSessionModel(workspace: workspace)
        let other = AppSessionModel(workspace: WorkspaceModel(service: WorkspaceFake(rowCount: 0)))
        let project = ProjectLibraryFake().projectSummary
        let open = Task { await session.openProject(project) }
        await gate.entered()
        XCTAssertEqual(session.openingProjectName, project.name)
        XCTAssertEqual(workspace.activationStage, "正在恢复任务…")
        XCTAssertNil(other.openingProjectName)
        let generation = session.generation
        await session.openProject(project)
        XCTAssertEqual(session.generation, generation)
        XCTAssertNil(session.navigationError)
        await gate.release()
        await open.value
        XCTAssertEqual(session.route, .workspace)
        XCTAssertNil(session.openingProjectName)
        XCTAssertNil(workspace.activationStage)
        try await workspace.close()
    }

    @MainActor
    func testProjectOpeningFailureClearsFeedbackAndPreservesProject() async throws {
        let workspace = WorkspaceModel(service: WorkspaceFake(rowCount: 0))
        try await workspace.activate(projectID: "original")
        // An editor barrier failure must keep the acquired project and route.
        workspace.flushEditor = { throw SlateSyncError(code: "TEST_SAVE", message: "保存失败") }
        let session = AppSessionModel(workspace: workspace)
        await session.openProject(ProjectLibraryFake().projectSummary)
        XCTAssertEqual(session.projectID, "original")
        XCTAssertEqual(session.route, .projects)
        XCTAssertEqual(session.navigationError?.code, "TEST_SAVE")
        XCTAssertNil(session.openingProjectName)
        XCTAssertNil(workspace.activationStage)
        XCTAssertFalse(workspace.isTransitioning)
        workspace.flushEditor = nil
        try await workspace.close()
    }

    @MainActor
    func testLateProjectOpenCannotOverrideNewerHelpNavigation() async throws {
        let gate = SM08TestGate()
        let workspace = WorkspaceModel(service: WorkspaceFake(rowCount: 0, loadGate: gate))
        let session = AppSessionModel(workspace: workspace)
        let project = ProjectLibraryFake().projectSummary
        let open = Task { await session.openProject(project) }
        await gate.entered()
        await session.navigate(to: .help)
        await gate.release()
        await open.value
        XCTAssertEqual(session.route, .help)
        // The completed read still has a valid workspace owner; commands and
        // navigation must use that same identity rather than a stale copy.
        XCTAssertEqual(session.projectID, workspace.projectID)
        XCTAssertEqual(session.projectID, project.id)
        try await workspace.close()
    }

    @MainActor
    func testReconciliationInvalidatesPendingProjectNavigation() async throws {
        let gate = SM08TestGate()
        let workspace = WorkspaceModel(service: WorkspaceFake(rowCount: 0, loadGate: gate))
        let session = AppSessionModel(workspace: workspace)
        let open = Task { await session.openProject(ProjectLibraryFake().projectSummary) }
        await gate.entered()
        session.reconcileClosedProject()
        await gate.release()
        await open.value
        XCTAssertEqual(session.route, .projects)
        try await workspace.close()
    }

    @MainActor
    func testInputAdmissionBlocksPickerAndDropDuringRecognition() async throws {
        let service = WorkspaceFake(rowCount: 0)
        let mediaService = SM08MediaAdmissionProbe()
        let media = MediaInputModel(service: mediaService)
        let metadata = MetadataScanModel(service: service)
        let recognition = RecognitionModel(service: service, settings: GlobalSettingsFake())
        let admission = SM08InputAdmissionProbe()
        media.permitsNewOperation = { !admission.recognitionRunning }
        metadata.permitsNewOperation = { !admission.recognitionRunning }
        recognition.permitsNewOperation = { !admission.recognitionRunning }
        var writes = 0
        media.onPrepared = { _ in writes += 1 }
        metadata.onResult = { _, _ in writes += 1 }
        let url = URL(fileURLWithPath: "/private/tmp/blocked-input")
        media.select(url)
        metadata.scan(url)
        recognition.importSlateCSV(Data(), filename: "blocked.csv", projectID: "p1", flush: {})
        for _ in 0..<20 { await Task.yield() }
        let blockedMedia = await mediaService.calls
        let blockedMetadata = await service.metadataScanCount
        let blockedSlateCSV = await service.slateCSVDecodeCount
        XCTAssertEqual(blockedMedia, 0)
        XCTAssertEqual(blockedMetadata, 0)
        XCTAssertEqual(blockedSlateCSV, 0)
        XCTAssertEqual(writes, 0)
        XCTAssertFalse(media.canAcceptInput)
        // Reopening admission must restore the same entry points.
        admission.recognitionRunning = false
        media.select(url)
        metadata.scan(url)
        recognition.importSlateCSV(Data(), filename: "allowed.csv", projectID: "p1", flush: {})
        for _ in 0..<200 {
            if await mediaService.calls == 1, await service.metadataScanCount == 1,
               await service.slateCSVDecodeCount == 1 { break }
            await Task.yield()
        }
        let allowedMedia = await mediaService.calls
        let allowedMetadata = await service.metadataScanCount
        let allowedSlateCSV = await service.slateCSVDecodeCount
        XCTAssertEqual(allowedMedia, 1)
        XCTAssertEqual(allowedMetadata, 1)
        XCTAssertEqual(allowedSlateCSV, 1)
        XCTAssertEqual(recognition.slateCSVRecords.count, 1)
        await media.drain()
        await metadata.drain()
        await recognition.drain()
    }

    @MainActor
    func testCSVDuplicateCommitDoesNotPublishAnotherSnapshot() async {
        let csv = ResolveCSVModel(service: WorkspaceFake(rowCount: 1))
        await csv.importData(Data(), filename: "测试.csv")
        var writes = 0
        csv.onTableChange = { _ in writes += 1 }
        let edit = CSVCellCommit(tableID: csv.tableID, rowID: 0, columnID: 1, revision: csv.revision, value: "中文校对")
        csv.receive(edit)
        csv.receive(edit)
        XCTAssertEqual(writes, 1)
        XCTAssertEqual(csv.table?.rows[0][1], "中文校对")
    }
}

/// Counts dispatch without reading the supplied file; denied input must never
/// reach an adapter, even through a late picker completion or workspace drop.
private actor SM08MediaAdmissionProbe: MediaInputWorkflowServing {
    private(set) var calls = 0
    func prepareInput(_ input: MediaInput) async throws -> PreparedDocument {
        calls += 1
        throw SlateSyncError(code: "TEST_INPUT", message: "测试输入")
    }
    func restoreInput(groups: [[String]], filename: String) async throws -> PreparedDocument {
        throw SlateSyncError(code: "TEST_UNUSED", message: "未使用")
    }
}
