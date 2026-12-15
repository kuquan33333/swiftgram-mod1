import XCTest
import SGAIEngine

final class AIHTTPTransportTests: XCTestCase {
    func testOpenAIRequestShape() throws {
        let config = SGAIConfig(provider: .openRouter, model: "openai/gpt-4o-mini")
        let request = try SGAIHTTPRequestBuilder.makeRequest(config: config, prompt: "hi", apiKey: "sk-test")
        XCTAssertEqual(request.url?.absoluteString, "https://openrouter.ai/api/v1/chat/completions")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer sk-test")
        let body = try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any]
        XCTAssertEqual(body?["model"] as? String, "openai/gpt-4o-mini")
        XCTAssertEqual(body?["stream"] as? Bool, false)
    }

    func testCustomEndpointNormalization() throws {
        let config = SGAIConfig(provider: .custom, model: "m", endpoint: "https://gateway.example.com/v1/")
        XCTAssertEqual(try SGAIHTTPRequestBuilder.endpointURL(config: config).absoluteString,
                       "https://gateway.example.com/v1/chat/completions")
        XCTAssertThrowsError(try SGAIHTTPRequestBuilder.endpointURL(config: SGAIConfig(provider: .custom, model: "m")))
    }

    func testGeminiRequestAndParse() throws {
        let config = SGAIConfig(provider: .gemini, model: "models/gemini-2.5-flash")
        let request = try SGAIHTTPRequestBuilder.makeRequest(config: config, prompt: "hi", apiKey: "AIza-test")
        XCTAssertEqual(request.url?.absoluteString,
                       "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent")
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-goog-api-key"), "AIza-test")
        let data = Data(#"{"candidates":[{"content":{"parts":[{"text":"Dạ còn hàng"},{"text":" ạ"}]}}]}"#.utf8)
        XCTAssertEqual(try SGAIHTTPRequestBuilder.parseResponse(provider: .gemini, data: data, statusCode: 200), "Dạ còn hàng ạ")
    }

    func testOpenAIParseAndErrors() throws {
        let ok = Data(#"{"choices":[{"message":{"content":"Xin chào"}}]}"#.utf8)
        XCTAssertEqual(try SGAIHTTPRequestBuilder.parseResponse(provider: .openAI, data: ok, statusCode: 200), "Xin chào")
        let err = Data(#"{"error":{"message":"invalid api key"}}"#.utf8)
        XCTAssertThrowsError(try SGAIHTTPRequestBuilder.parseResponse(provider: .openAI, data: err, statusCode: 401)) {
            XCTAssertEqual($0 as? SGAIHTTPError, .httpStatus(401, "invalid api key"))
        }
        XCTAssertThrowsError(try SGAIHTTPRequestBuilder.makeRequest(
            config: SGAIConfig(provider: .openAI, model: "m"), prompt: "hi", apiKey: "")) {
            XCTAssertEqual($0 as? SGAIHTTPError, .missingAPIKey)
        }
    }
}

extension AIHTTPTransportTests {
    func testProviderEndpointAllowlist() throws {
        // Host lạ với provider hãng: chặn, bắt chọn custom.
        XCTAssertThrowsError(try SGAIHTTPRequestBuilder.endpointURL(
            config: SGAIConfig(provider: .openAI, model: "m", endpoint: "https://evil.example.com/v1")))
        XCTAssertThrowsError(try SGAIHTTPRequestBuilder.modelsEndpointURL(
            config: SGAIConfig(provider: .gemini, model: "m", endpoint: "https://api.openai.com/v1")))
        // Userinfo lừa host và cổng lạ đều chặn.
        XCTAssertThrowsError(try SGAIHTTPRequestBuilder.endpointURL(
            config: SGAIConfig(provider: .openAI, model: "m", endpoint: "https://api.openai.com@evil.example.com/v1")))
        XCTAssertThrowsError(try SGAIHTTPRequestBuilder.endpointURL(
            config: SGAIConfig(provider: .openAI, model: "m", endpoint: "https://api.openai.com:8443/v1")))
        // Host chính thức vẫn được, custom có cảnh báo rõ.
        XCTAssertEqual(try SGAIHTTPRequestBuilder.endpointURL(
            config: SGAIConfig(provider: .openAI, model: "m", endpoint: "https://api.openai.com/v1")).host,
            "api.openai.com")
        let warning = SGAIHTTPRequestBuilder.endpointWarning(
            config: SGAIConfig(provider: .custom, model: "m", endpoint: "https://gateway.example.com/v1"))
        XCTAssertTrue(warning?.contains("gateway.example.com") == true)
        XCTAssertNotNil(SGAIHTTPRequestBuilder.endpointWarning(
            config: SGAIConfig(provider: .openAI, model: "m", endpoint: "https://gateway.example.com/v1")))
    }
}
