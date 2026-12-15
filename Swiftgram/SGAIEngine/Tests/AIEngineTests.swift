import XCTest
import SGBusinessCore
import SGAIEngine

private struct StubTransport: SGAIChatTransport {
    var reply: String
    func complete(config: SGAIConfig, prompt: String) async throws -> String { reply }
}

final class AIEngineTests: XCTestCase {
    private func makeEngine() -> SGAIEngine {
        SGAIEngine(
            config: SGAIConfig(provider: .openRouter, model: "test-model", personaName: "Lan", shopName: "Shop Anh Khoi"),
            catalog: SGShopCatalog(
                products: [SGProduct(id: "ao1", name: "Áo thun đen", priceVND: 250_000, stock: 4, keywords: ["áo", "màu đen"])],
                knowledge: [SGKnowledgeItem(title: "Ship", content: "Giao 1-2 ngày nội thành.", keywords: ["ship"])],
                knownFeesVND: [25_000]
            )
        )
    }

    func testPromptContainsCatalogFactsOnly() {
        let prompt = makeEngine().buildPrompt(customerMessage: "Áo màu đen giá bao nhiêu, ship sao?")
        XCTAssertTrue(prompt.contains("250000 VND"))
        XCTAssertTrue(prompt.contains("Giao 1-2 ngày"))
        XCTAssertFalse(prompt.lowercased().contains("api key"))
    }

    func testExtractAmounts() {
        XCTAssertEqual(SGAIReplyValidator.extractAmountsVND(from: "Giá 250.000đ, ship 25k"), [250_000, 25_000])
        XCTAssertEqual(SGAIReplyValidator.extractAmountsVND(from: "Combo 1,5 triệu"), [1_500_000])
        // Size/số lượng nhỏ không bị bắt nhầm là tiền.
        XCTAssertTrue(SGAIReplyValidator.extractAmountsVND(from: "Còn size M, lấy 2 chiếc").isEmpty)
    }

    func testReplyValidation() async {
        let engine = makeEngine()
        let ok = await engine.suggestReply(
            customerMessage: "Áo đen giá?",
            transport: StubTransport(reply: "Dạ áo thun đen 250.000đ, ship 25k ạ")
        )
        if case .ok = ok {} else { XCTFail("expected ok, got \(ok)") }

        let invented = await engine.suggestReply(
            customerMessage: "Áo đen giá?",
            transport: StubTransport(reply: "Dạ hôm nay sale còn 199.000đ ạ")
        )
        if case .needsHuman(let reason, _) = invented {
            XCTAssertTrue(reason.hasPrefix("price-outside-catalog"))
        } else {
            XCTFail("expected needsHuman, got \(invented)")
        }
    }
}
