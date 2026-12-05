import Foundation
import SlateSyncDomain
@testable import SlateSyncWorkflow
import XCTest

private actor SM07PipelineTransport: ProviderHTTPTransporting {
    let fixedContent: String?
    let inventory: String?
    let rejectsInventoryFormat: Bool
    init(fixedContent: String? = nil, inventory: String? = nil, rejectsInventoryFormat: Bool = false) {
        self.fixedContent = fixedContent
        self.inventory = inventory
        self.rejectsInventoryFormat = rejectsInventoryFormat
    }
    var calls = 0
    var active = 0
    var maximumActive = 0
    var bodies: [Data] = []
    func send(_ request: ProviderTransportRequest) async throws -> ProviderTransportResponse {
        calls += 1; active += 1; maximumActive = max(maximumActive, active)
        bodies.append(request.body ?? Data())
        defer { active -= 1 }
        try await Task.sleep(for: .milliseconds(5))
        let bodyText = String(data: request.body ?? Data(), encoding: .utf8) ?? ""
        let scene = bodyText.contains("冲突复核") ? "003" : bodyText.contains("核心字段查漏") ? "002" : "001"
        let isInventory = bodyText.contains(VerticalCameraInventory.system)
        if isInventory && rejectsInventoryFormat {
            return .init(status: 422, body: Data(#"{"error":{"message":"Unsupported response_format json_schema"}}"#.utf8))
        }
        let fixture = isInventory ? inventory : fixedContent
        let content = fixture ?? #"{"sheetTitle":"sheet","records":[{"cardNumber":"A001","videoCode":"C001","scene":"SCENE","shot":"1","take":"1","takeStatus":"过","description":null,"comments":null,"shotSize":null,"cameraPosition":null,"confidence":"high"}],"warnings":[]}"#.replacingOccurrences(of: "SCENE", with: scene)
        let response = #"{"output_text":"TEXT","usage":{"input_tokens":1,"output_tokens":2}}"#.replacingOccurrences(of: "TEXT", with: content.replacingOccurrences(of: "\"", with: "\\\""))
        return .init(status: 200, body: Data(response.utf8))
    }
    func close() {}
}

@MainActor final class SM07PagePipelineTests: XCTestCase {
    func testVerticalCameraBindingEntersBothStandardAndIndependentAudit() async throws {
        let main = #"{"records":[{"cardNumber":"C018","videoCode":"C015","scene":"50","shot":"2","take":"1"},{"cardNumber":"C018","videoCode":"C005","scene":"50","shot":"2","take":"1"}]}"#
        let ledger = #"{"cameraRolls":{"A":["A023"],"C":["C018"]},"cells":[{"sourceCell":"2A","videoCode":"A015"},{"sourceCell":"2C","videoCode":"C005"}]}"#
        let index = try PreparedImage(jpeg: Data([255,216,255,9,255,217]), width: 10, height: 10)
        let full = try image()
        let page = RecognitionPageInput(pageNumber: 1, views: [.init(viewIndex: 0, viewType: .full, image: full)],
                                        verticalCamera: .init(image: index, groupCount: 2))
        for accuracy in [ProjectSettings.AccuracyMode.standard, .high] {
            let transport = SM07PipelineTransport(fixedContent: main, inventory: ledger)
            let client = ProviderRecognitionClient(transport: transport)
            let result = try await RecognitionPagePipeline(client: client).run(pages: [page], provider: provider(), model: model(),
                accuracy: accuracy, formats: .init(), prompts: ("primary","audit","review"), filename: "vertical")
            XCTAssertEqual(result.result.records.map(\.cardNumber), ["A023","C018"])
            XCTAssertEqual(result.result.records.map(\.shot), ["02","02"])
            let bodies = await transport.bodies
            XCTAssertEqual(bodies.count, accuracy == .standard ? 2 : 3)
            let all = try bodies.map { body -> [String] in
                let root = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
                let input = try XCTUnwrap(root["input"] as? [[String: Any]])
                return input.flatMap { ($0["content"] as? [[String: Any]])?.compactMap { $0["image_url"] as? String } ?? [] }
            }
            XCTAssertEqual(all.filter { $0 == [index.dataURL] }.count, 1)
            XCTAssertEqual(all.filter { $0 == [full.dataURL] }.count, bodies.count - 1)
            await client.close()
        }
        // An unreadable check preserves the main fields, withholds the reel,
        // and cannot trigger a second verification call.
        for rejectsFormat in [false, true] {
            let transport = SM07PipelineTransport(fixedContent: main, inventory: "{}", rejectsInventoryFormat: rejectsFormat)
            let client = ProviderRecognitionClient(transport: transport)
            let held = try await RecognitionPagePipeline(client: client).run(pages: [page], provider: provider(), model: model(),
                accuracy: .standard, formats: .init(), prompts: ("p","a","r"), filename: "vertical")
            XCTAssertEqual(held.result.records.map(\.cardNumber), [nil,nil])
            XCTAssertEqual(held.result.records.map(\.take), ["01","01"])
            let calls = await transport.calls
            XCTAssertEqual(calls, 2)
            await client.close()
        }
    }

    // Exercise extraction and page-local failover through the real pipeline with an offline transport.
    func testLengthTruncationRetriesOnlyAffectedPageOnVerifiedBackup() async throws {
        let primaryID = "openai-compatible:123e4567-e89b-42d3-a456-426614174000"
        let backupID = "openai-compatible:123e4567-e89b-42d3-a456-426614174001"
        let registry = ProviderRegistry(customProviders: [primaryID, backupID].map { id in
            .init(id: id, name: id, baseUrl: "https://example.com/v1", manualModelIds: ["vision"], revision: 1,
                capabilityCache: ["vision": .init(status: .verified, revision: 1, jsonMode: .jsonSchema)])
        })
        let provider = try await registry.descriptor(providerID: primaryID)
        let model = try await registry.resolveModel(providerID: primaryID, modelID: "vision")
        let transport = ReviewTruncationTransport(primary: primaryID)
        let client = ProviderRecognitionClient(transport: transport)
        let image = try PreparedImage(jpeg: Data([255, 216, 255, 217]), width: 1, height: 1)
        do {
            _ = try await RecognitionPagePipeline(client: client).run(
                pages: (1...2).map { .init(pageNumber: $0, views: [.init(viewIndex: 0, viewType: .full, image: image)]) },
                provider: provider, model: model, accuracy: .standard, formats: .init(),
                prompts: ("p", "a", "r"), pageConcurrency: 1, filename: "fixture", candidates: [
                    .init(providerID: primaryID, modelID: "vision"), .init(providerID: backupID, modelID: "vision")
                ], registry: registry, failoverState: RecognitionFailoverState())
        } catch { XCTFail("Verified backup should recover a primary-only output limit: \(error)") }
        let calls = await transport.calls
        XCTAssertEqual(calls, [primaryID, backupID, primaryID], "Truncation must not disable the provider for other pages")
        await client.close()
    }

    func testAuditAndReviewKeepFullPageReferenceForColumnsOutsideDetailCrops() async throws {
        let transport = SM07PipelineTransport()
        let pipeline = RecognitionPagePipeline(client: ProviderRecognitionClient(transport: transport))
        let full = try PreparedImage(jpeg: Data([255,216,255,1,255,217]), width: 2, height: 2)
        let detail = try PreparedImage(jpeg: Data([255,216,255,2,255,217]), width: 1, height: 2)
        _ = try await pipeline.run(pages: [.init(pageNumber: 1, views: [
            .init(viewIndex: 0, viewType: .full, image: full), .init(viewIndex: 1, viewType: .coreDetail, image: detail)
        ])], provider: provider(), model: model(), accuracy: .high, formats: .init(), prompts: ("p", "a", "r"), filename: "slate")
        func strings(_ value: JSONValue) -> [String] {
            switch value {
            case .string(let text): [text]
            case .array(let values): values.flatMap(strings)
            case .object(let values): values.values.flatMap(strings)
            default: []
            }
        }
        let bodies = await transport.bodies
        XCTAssertEqual(bodies.count, 3)
        for body in bodies {
            let content = strings(try JSONDecoder().decode(JSONValue.self, from: body))
            XCTAssertTrue(content.contains(full.dataURL))
            XCTAssertTrue(content.contains(detail.dataURL))
        }
    }
    private func image() throws -> PreparedImage { try .init(jpeg: Data([0xff, 0xd8, 0xff, 0xd9]), width: 1, height: 1) }
    private func provider() -> ProviderDescriptor { .init(id: "openai", label: "OpenAI", origin: .builtin, providerKind: .openAI, baseURL: URL(string: "https://example.com/v1")!, transport: .responses) }
    private func model() -> ResolvedModel { .init(publicID: "m", apiID: "m", providerID: "openai", label: "m") }

    func testPAG01PAG07StandardBoundedAndOrdered() async throws {
        let transport = SM07PipelineTransport(), pipeline = RecognitionPagePipeline(client: ProviderRecognitionClient(transport: transport))
        let pages = try (1...5).map { RecognitionPageInput(pageNumber: $0, views: [.init(viewIndex: 0, viewType: .full, image: try image())]) }
        let output = try await pipeline.run(pages: pages, provider: provider(), model: model(), accuracy: .standard, formats: .init(), prompts: ("p", "a", "r"), pageConcurrency: 2, filename: "slate")
        let calls = await transport.calls
        let maximumActive = await transport.maximumActive
        XCTAssertEqual(output.pages.map(\.pageNumber), [1, 2, 3, 4, 5]); XCTAssertEqual(output.stageCount, 5); XCTAssertEqual(calls, 5); XCTAssertLessThanOrEqual(maximumActive, 2)
        XCTAssertEqual(output.result.records.map(\.sourcePage), [1, 2, 3, 4, 5])
    }

    func testPAG02PAG03PAG04PAG05HighRunsAuditAndTargetReview() async throws {
        let transport = SM07PipelineTransport(), pipeline = RecognitionPagePipeline(client: ProviderRecognitionClient(transport: transport))
        let views: [PreparedMediaView] = try [
            .init(viewIndex: 0, viewType: .full, image: image()),
            .init(viewIndex: 1, viewType: .coreDetail, image: image())
        ]
        let output = try await pipeline.run(pages: [.init(pageNumber: 1, views: views)], provider: provider(), model: model(), accuracy: .high, formats: .init(), prompts: ("p", "a", "r"), filename: "slate")
        let calls = await transport.calls
        XCTAssertEqual(output.stageCount, 3); XCTAssertEqual(calls, 3); XCTAssertEqual(output.result.records.first?.scene, "003"); XCTAssertEqual(output.usage?.inputTokens, 3)
    }

    func testPAG06CancellationDrainsSiblings() async throws {
        let transport = SM07PipelineTransport(), pipeline = RecognitionPagePipeline(client: ProviderRecognitionClient(transport: transport))
        let pages = try (1...6).map { RecognitionPageInput(pageNumber: $0, views: [.init(viewIndex: 0, viewType: .full, image: try image())]) }
        let task = Task { try await pipeline.run(pages: pages, provider: provider(), model: model(), accuracy: .standard, formats: .init(), prompts: ("p", "a", "r"), pageConcurrency: 2, filename: "slate") }
        task.cancel()
        do { _ = try await task.value; XCTFail() } catch { XCTAssertEqual((error as? SlateSyncError)?.code, "RECOGNITION_CANCELED") }
        let active = await transport.active
        XCTAssertEqual(active, 0)
    }
}

private actor ReviewTruncationTransport: ProviderHTTPTransporting {
    let primary: String
    var calls: [String] = []
    init(primary: String) { self.primary = primary }
    func send(_ request: ProviderTransportRequest) async throws -> ProviderTransportResponse {
        calls.append(request.provider.id)
        let sheet = #"{"sheetTitle":"fixture","records":[],"warnings":[]}"#
        let root: JSONValue = .object(["choices": .array([.object([
            "finish_reason": .string(request.provider.id == primary && calls.count == 1 ? "length" : "stop"),
            "message": .object(["content": .string(sheet)])
        ])])])
        return .init(status: 200, body: try JSONEncoder().encode(root))
    }
    func close() {}
}
