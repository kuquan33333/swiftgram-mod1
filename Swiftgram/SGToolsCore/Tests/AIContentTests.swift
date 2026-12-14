import Foundation
import XCTest
@testable import SGToolsCore

final class AIContentTests: XCTestCase {
    func testProviderRequestsAndParsing() throws {
        for provider in AIProvider.allCases {
            var config = AIConfig()
            config.provider = provider
            config.baseURL = provider == .compatible ? "https://example.com/v1" : provider.defaultBaseURL
            config.model = "test-model"
            let spec = try AIRequestBuilder.build(config: config, task: .rewrite, input: "hello", apiKey: "secret-key")
            XCTAssertEqual(spec.url.scheme, "https")
            XCTAssertFalse(String(decoding: spec.body, as: UTF8.self).contains("secret-key"))
        }
        let openAI = Data(#"{"choices":[{"message":{"content":"draft text"}}]}"#.utf8)
        XCTAssertEqual(try AIRequestBuilder.parseResponse(provider: .openAI, data: openAI, maxCharacters: 100), "draft text")
        let claude = Data(#"{"content":[{"type":"text","text":"hello "},{"type":"text","text":"world"}]}"#.utf8)
        XCTAssertEqual(try AIRequestBuilder.parseResponse(provider: .claude, data: claude, maxCharacters: 100), "hello world")
        let gemini = Data(#"{"candidates":[{"content":{"parts":[{"text":"xin chao"}]}}]}"#.utf8)
        XCTAssertEqual(try AIRequestBuilder.parseResponse(provider: .gemini, data: gemini, maxCharacters: 100), "xin chao")
        XCTAssertThrowsError(try AIRequestBuilder.parseResponse(provider: .openAI, data: Data("{}".utf8), maxCharacters: 100))
        var bad = AIConfig(); bad.baseURL = "http://insecure.example"; bad.model = "m"
        XCTAssertThrowsError(try bad.validated())
        XCTAssertFalse(AIRequestBuilder.redactedError("failed sk-1234567890abcdef").contains("sk-1234"))
    }
    func testUsageLimitAndContentStore() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let usage = AIUsageStore(directory: dir, accountID: 1)
        try usage.reserve(limit: 2); try usage.reserve(limit: 2)
        XCTAssertThrowsError(try usage.reserve(limit: 2))
        let store = ContentStore(directory: dir, accountID: 1)
        var draft = ContentDraft(accountID: 1, title: "Post", text: "Noi dung")
        draft.plannedAt = Date(timeIntervalSince1970: 2000)
        draft.pollQuestion = "Chon?"; draft.pollOptions = ["A", "B"]
        try store.saveDraft(draft)
        XCTAssertEqual(try store.calendar(from: Date(timeIntervalSince1970: 1000), to: Date(timeIntervalSince1970: 3000)).count, 1)
        XCTAssertTrue(try XCTUnwrap(try store.drafts().first).preview.contains("Chon?"))
        XCTAssertThrowsError(try ContentStore(directory: dir, accountID: 2).saveDraft(draft))
        let template = ContentTemplate(name: "Chao", text: "Xin chao {name}, san pham {product}")
        XCTAssertEqual(template.placeholders, ["name", "product"])
        XCTAssertEqual(template.rendered(values: ["name": "An", "product": "X"]), "Xin chao An, san pham X")
        try store.saveTemplate(template)
        XCTAssertEqual(try store.templates().count, 1)
        XCTAssertEqual(HashtagHelper.normalize(["sale", "#Sale", "khuyen mai"]), ["#sale", "#khuyenmai"])
    }
}
