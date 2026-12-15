import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
import SGAIEngine

final class AIModelDiscoveryTests: XCTestCase {
    func testModelsEndpointsAndHeadersPerProvider() throws {
        let cases: [(SGAIProviderKind, String?, String)] = [
            (.openAI, nil, "https://api.openai.com/v1/models"),
            (.openRouter, nil, "https://openrouter.ai/api/v1/models"),
            (.deepSeek, nil, "https://api.deepseek.com/models"),
            (.claude, nil, "https://api.anthropic.com/v1/models?limit=1000"),
            (.gemini, nil, "https://generativelanguage.googleapis.com/v1beta/models?pageSize=1000"),
            (.custom, "https://gateway.example.com/v1/chat/completions", "https://gateway.example.com/v1/models"),
            (.custom, "https://gateway.example.com/v1/", "https://gateway.example.com/v1/models"),
        ]
        for (provider, endpoint, expected) in cases {
            let config = SGAIConfig(provider: provider, model: "", endpoint: endpoint)
            XCTAssertEqual(try SGAIHTTPRequestBuilder.modelsEndpointURL(config: config).absoluteString, expected)
        }

        let claude = try SGAIHTTPRequestBuilder.makeModelsRequest(
            config: SGAIConfig(provider: .claude, model: ""),
            apiKey: "sk-ant-test"
        )
        XCTAssertEqual(claude.value(forHTTPHeaderField: "x-api-key"), "sk-ant-test")
        XCTAssertEqual(claude.value(forHTTPHeaderField: "anthropic-version"), "2023-06-01")

        let gemini = try SGAIHTTPRequestBuilder.makeModelsRequest(
            config: SGAIConfig(provider: .gemini, model: ""),
            apiKey: "AIza-test"
        )
        XCTAssertEqual(gemini.value(forHTTPHeaderField: "x-goog-api-key"), "AIza-test")
    }

    func testParseAndFilterOpenRouterModels() throws {
        let data = Data(#"""
        {"data":[
          {"id":"openai/gpt-4o-mini","name":"GPT-4o mini","context_length":128000,
           "architecture":{"input_modalities":["text","image"],"output_modalities":["text"]},
           "pricing":{"prompt":"0.00000015","completion":"0.0000006"}},
          {"id":"openai/text-embedding-3-small","architecture":{"input_modalities":["text"],"output_modalities":["embedding"]}},
          {"id":"openai/gpt-4o-audio-preview","architecture":{"input_modalities":["text"],"output_modalities":["audio"]}},
          {"id":"anthropic/claude-3.5-haiku","architecture":{"modality":"text->text"}}
        ]}
        """#.utf8)
        let models = try SGAIHTTPRequestBuilder.parseModels(provider: .openRouter, data: data, statusCode: 200)
        let ranked = SGAIModelCatalog.rankedChatModels(from: models, provider: .openRouter)
        XCTAssertEqual(ranked.map { $0.id }, ["openai/gpt-4o-mini", "anthropic/claude-3.5-haiku"])
        XCTAssertEqual(ranked.first?.promptPriceUSD, 0.00000015)
    }

    func testParseGeminiAndClaudeModels() throws {
        let geminiData = Data(#"""
        {"models":[
          {"name":"models/gemini-2.5-flash","displayName":"Gemini 2.5 Flash",
           "supportedGenerationMethods":["generateContent"],"inputTokenLimit":1048576},
          {"name":"models/gemini-2.5-flash-preview-tts","supportedGenerationMethods":["generateContent"]},
          {"name":"models/text-embedding-004","supportedGenerationMethods":["embedContent"]}
        ]}
        """#.utf8)
        let gemini = try SGAIHTTPRequestBuilder.parseModels(provider: .gemini, data: geminiData, statusCode: 200)
        XCTAssertEqual(
            SGAIModelCatalog.rankedChatModels(from: gemini, provider: .gemini).map { $0.id },
            ["gemini-2.5-flash"]
        )

        let claudeData = Data(#"""
        {"data":[
          {"id":"claude-opus-4-1","display_name":"Claude Opus"},
          {"id":"claude-haiku-4-5","display_name":"Claude Haiku"}
        ]}
        """#.utf8)
        let claude = try SGAIHTTPRequestBuilder.parseModels(provider: .claude, data: claudeData, statusCode: 200)
        XCTAssertEqual(
            SGAIModelCatalog.preferredModel(from: claude, provider: .claude),
            "claude-haiku-4-5"
        )
        // Model đang chọn còn hoạt động thì không tự đổi.
        XCTAssertEqual(
            SGAIModelCatalog.preferredModel(from: claude, provider: .claude, currentModel: "claude-opus-4-1"),
            "claude-opus-4-1"
        )
    }

    func testListDiscoverAndConnectionWithInjectedLoader() async {
        let transport = SGAIHTTPTransport(apiKey: "sk-test", dataLoader: { request in
            let url = try XCTUnwrap(request.url)
            let response = try XCTUnwrap(HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            ))
            if url.path.hasSuffix("/models") {
                return (Data(#"{"data":[{"id":"gpt-4o"},{"id":"gpt-4o-mini"},{"id":"whisper-1"}]}"#.utf8), response)
            }
            return (Data(#"{"choices":[{"message":{"content":"OK"}}]}"#.utf8), response)
        })

        let config = SGAIConfig(provider: .openAI, model: "")
        let discovery = try? await transport.discoverModels(config: config)
        XCTAssertEqual(discovery?.selectedModel, "gpt-4o-mini")
        XCTAssertEqual(discovery?.chatModels.map { $0.id }, ["gpt-4o-mini", "gpt-4o"])

        let result = await transport.testConnection(config: config)
        XCTAssertTrue(result.isSuccess)
        XCTAssertEqual(result.selectedModel, "gpt-4o-mini")
        XCTAssertEqual(result.responsePreview, "OK")
        XCTAssertNil(result.errorMessage)
    }

    func testConnectionFailureReturnsProviderError() async {
        let transport = SGAIHTTPTransport(apiKey: "bad-key", dataLoader: { request in
            let url = try XCTUnwrap(request.url)
            let response = try XCTUnwrap(HTTPURLResponse(
                url: url,
                statusCode: 401,
                httpVersion: nil,
                headerFields: nil
            ))
            return (Data(#"{"error":{"message":"invalid api key"}}"#.utf8), response)
        })
        let result = await transport.testConnection(config: SGAIConfig(provider: .deepSeek, model: ""))
        XCTAssertFalse(result.isSuccess)
        XCTAssertEqual(result.errorMessage, "HTTP 401: invalid api key")
    }
}
