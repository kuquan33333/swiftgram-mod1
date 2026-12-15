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

    func testIntentHandoffClassification() {
        let catalog = makeEngine().catalog
        XCTAssertEqual(
            SGAIIntentClassifier.classify(message: "Hàng lỗi, tôi muốn khiếu nại", catalog: catalog).intent,
            .complaint
        )
        XCTAssertTrue(SGAIIntentClassifier.classify(message: "Giảm giá thêm được không shop?", catalog: catalog).shouldHandoff)
        XCTAssertTrue(SGAIIntentClassifier.classify(message: "Cho gặp nhân viên thật", catalog: catalog).shouldHandoff)
        XCTAssertTrue(SGAIIntentClassifier.classify(message: "200k được không?", catalog: catalog).shouldHandoff)
        XCTAssertEqual(
            SGAIIntentClassifier.classify(message: "Bảo hành bao lâu?", catalog: catalog).intent,
            .missingData
        )
        XCTAssertFalse(SGAIIntentClassifier.classify(message: "Áo màu đen giá bao nhiêu?", catalog: catalog).shouldHandoff)
    }

    func testHandoffDoesNotCallTransport() async {
        final class CountingTransport: SGAIChatTransport, @unchecked Sendable {
            var calls = 0
            func complete(config: SGAIConfig, prompt: String) async throws -> String {
                calls += 1
                return "Dạ em xử lý ạ"
            }
        }
        let transport = CountingTransport()
        let outcome = await makeEngine().suggestReply(
            customerMessage: "Giao sai hàng rồi, shop xử lý sao?",
            transport: transport
        )
        XCTAssertEqual(transport.calls, 0)
        if case .needsHuman(let reason, _) = outcome {
            XCTAssertEqual(reason, "intent-complaint")
        } else {
            XCTFail("expected handoff, got \(outcome)")
        }
    }

    func testStockFeeDiscountValidation() async {
        let engine = makeEngine()
        let inventedStock = await engine.suggestReply(
            customerMessage: "Áo đen còn hàng không?",
            transport: StubTransport(reply: "Dạ còn 50 chiếc, giá 250.000đ ạ")
        )
        if case .needsHuman(let reason, _) = inventedStock {
            XCTAssertTrue(reason.contains("stock:50"), reason)
        } else { XCTFail("expected stock handoff, got \(inventedStock)") }

        let inventedFee = await engine.suggestReply(
            customerMessage: "Áo đen ship sao?",
            transport: StubTransport(reply: "Dạ áo 250.000đ, ship 250.000đ ạ")
        )
        if case .needsHuman(let reason, _) = inventedFee {
            XCTAssertTrue(reason.contains("fee:250000"), reason)
        } else { XCTFail("expected fee handoff, got \(inventedFee)") }

        let inventedDiscount = await engine.suggestReply(
            customerMessage: "Áo đen giá?",
            transport: StubTransport(reply: "Dạ áo 250.000đ, hôm nay giảm 30% ạ")
        )
        if case .needsHuman(let reason, _) = inventedDiscount {
            XCTAssertTrue(reason.contains("discount:30%"), reason)
        } else { XCTFail("expected discount handoff, got \(inventedDiscount)") }

        let valid = await engine.suggestReply(
            customerMessage: "Áo đen còn hàng không, ship sao?",
            transport: StubTransport(reply: "Dạ còn 4 chiếc, giá 250.000đ, ship 25k ạ")
        )
        if case .ok = valid {} else { XCTFail("expected ok, got \(valid)") }
    }

    func testBubbleSplitting() {
        let bubbles = SGAIReplyBubbleSplitter.split(
            "Dạ áo thun đen còn 4 chiếc ạ. Giá 250.000đ, ship 25k.\nAnh lấy size nào để em giữ hàng nhé?",
            maxCharacters: 60,
            maxBubbles: 4
        )
        XCTAssertGreaterThan(bubbles.count, 1)
        XCTAssertLessThanOrEqual(bubbles.count, 4)
        XCTAssertTrue(bubbles.allSatisfy { !$0.text.isEmpty && $0.delaySeconds > 0 })
        XCTAssertTrue(bubbles.map { $0.text }.joined(separator: " ").contains("250.000đ"))
        XCTAssertTrue(SGAIReplyOutcome.needsHuman(reason: "x", draft: "nháp").bubbles.isEmpty)
    }
}

extension AIEngineTests {
    func testExtractAmountsCommaAndVietnameseWords() {
        XCTAssertEqual(SGAIReplyValidator.extractAmountsVND(from: "Giá 250,000đ"), [250_000])
        XCTAssertEqual(SGAIReplyValidator.extractAmountsVND(from: "Giá 1,500,000đ"), [1_500_000])
        XCTAssertEqual(SGAIReplyValidator.extractAmountsVND(from: "Giá hai trăm năm mươi nghìn"), [250_000])
        XCTAssertEqual(SGAIReplyValidator.extractAmountsVND(from: "Giá mot trieu nam tram nghin dong"), [1_500_000])
        XCTAssertEqual(SGAIReplyValidator.extractAmountsVND(from: "Giá hai trăm rưỡi nghìn"), [250_000])
        XCTAssertTrue(SGAIReplyValidator.extractAmountsVND(from: "Lấy hai chiếc size ba mươi").isEmpty)
    }

    func testStockMustMatchMentionedProduct() {
        let catalog = SGShopCatalog(products: [
            SGProduct(id: "ao", name: "Áo thun đen", priceVND: 250_000, stock: 4, keywords: ["áo đen"]),
            SGProduct(id: "quan", name: "Quần jean", priceVND: 400_000, stock: 50, keywords: ["quần"]),
        ])
        // 50 là tồn của quần, không được dùng cho áo.
        let wrong = SGAIReplyValidator.validate(reply: "Áo đen còn 50 chiếc ạ", catalog: catalog)
        XCTAssertTrue(wrong.contains { $0.kind == .stock }, "\(wrong)")
        let right = SGAIReplyValidator.validate(reply: "Áo đen, còn 4 chiếc ạ", catalog: catalog)
        XCTAssertFalse(right.contains { $0.kind == .stock }, "\(right)")
        let outWrong = SGAIReplyValidator.validate(reply: "Áo đen hết hàng ạ", catalog: catalog)
        XCTAssertTrue(outWrong.contains { $0.kind == .availability }, "\(outWrong)")
    }
}
