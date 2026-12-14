import Foundation
import XCTest
@testable import SGToolsCore

final class AIPrivacyTests: XCTestCase {
    func testBuiltInEndpointAndCustomURLValidation() throws {
        var config = AIConfig()
        config.model = "test"
        config.baseURL = "https://example.com/v1"
        XCTAssertThrowsError(try config.validated())
        config.baseURL = AIProvider.openAI.defaultBaseURL
        XCTAssertNoThrow(try config.validated())
        XCTAssertThrowsError(try AIRequestBuilder.build(config: config, task: .draft, input: "test", apiKey: "key\ninvalid"))
        config.provider = .compatible
        config.baseURL = "https://example.com/v1"
        XCTAssertNoThrow(try config.validated())
        config.baseURL += "?key=secret"
        XCTAssertThrowsError(try config.validated())
        config.provider = .gemini
        config.baseURL = AIProvider.gemini.defaultBaseURL
        config.model = "../bad"
        XCTAssertThrowsError(try config.validated())
    }

    func testUsageCorruptionAndClockRollbackFailClosed() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = AIUsageStore(directory: dir, accountID: 1)
        let date = Date(timeIntervalSince1970: 200000)
        try store.reserve(limit: 2, at: date)
        XCTAssertThrowsError(try store.reserve(limit: 2, at: date.addingTimeInterval(-86400)))
        try store.reserve(limit: 2, at: date)
        XCTAssertThrowsError(try store.reserve(limit: 2, at: date))
        let file = dir.appendingPathComponent("ai-usage-1.json")
        let corrupt = Data("not json".utf8)
        try corrupt.write(to: file)
        XCTAssertThrowsError(try store.reserve(limit: 2, at: date))
        XCTAssertEqual(try Data(contentsOf: file), corrupt)
        XCTAssertNoThrow(try AIUsageStore(directory: dir, accountID: 2).reserve(limit: 2, at: date))
    }
}
