import XCTest
@testable import SGAIEngine

final class AIAuditRegressionTests: XCTestCase {
    func testAmountSuffixWordBoundaryAndSmallCurrency() {
        XCTAssertTrue(SGAIReplyValidator.extractAmountsVND(from: "Hộp nặng 250 kg, dài 5 trang").isEmpty)
        XCTAssertEqual(SGAIReplyValidator.extractAmountsVND(from: "Giá 9000 đồng"), [9_000])
        XCTAssertEqual(SGAIReplyValidator.extractAmountsVND(from: "Giá 250 nghin"), [250_000])
        XCTAssertEqual(SGAIReplyValidator.extractAmountsVND(from: "Giá 1 trieu"), [1_000_000])
    }

    func testCatalogMatchingWithoutDiacritics() {
        let catalog = SGShopCatalog(products: [
            SGProduct(id: "ao", name: "Áo thun đen", priceVND: 250_000, keywords: ["màu đen"]),
        ])
        XCTAssertEqual(catalog.matchedProducts(for: "ao thun den gia bao nhieu").first?.id, "ao")
        XCTAssertEqual(catalog.matchedProducts(for: "mau den con khong").first?.id, "ao")
    }

    func testPriceOfOtherProductAndNegationsAndDiscountBoundary() {
        let catalog = SGShopCatalog(
            products: [
                SGProduct(id: "ao", name: "Áo thun đen", priceVND: 250_000, stock: 0, keywords: ["áo đen"]),
                SGProduct(id: "quan", name: "Quần jean", priceVND: 400_000, stock: 5, keywords: ["quần"]),
            ],
            knowledge: [SGKnowledgeItem(title: "Ưu đãi", content: "Giảm 15% đơn đầu, shop không bao ship.")])
        // Báo giá quần cho áo là sai giá dù 400k có trong catalog.
        let wrongPrice = SGAIReplyValidator.validate(
            reply: "Áo đen giá 400.000đ ạ", catalog: catalog)
        XCTAssertTrue(wrongPrice.contains { $0.kind == .price }, "\(wrongPrice)")
        // "không còn hàng" đúng với stock 0, không bị coi là hứa còn hàng.
        let outOfStock = SGAIReplyValidator.validate(
            reply: "Áo đen không còn hàng ạ", catalog: catalog)
        XCTAssertFalse(outOfStock.contains { $0.kind == .availability }, "\(outOfStock)")
        // Kiến thức giảm 15% không công bố giảm 5%; "không bao ship"
        // không công bố freeship.
        let discount = SGAIReplyValidator.validate(
            reply: "Dạ hôm nay giảm 5% ạ", catalog: catalog)
        XCTAssertTrue(discount.contains { $0.kind == .discount }, "\(discount)")
        let freeship = SGAIReplyValidator.validate(
            reply: "Dạ shop bao ship ạ", catalog: catalog)
        XCTAssertTrue(freeship.contains { $0.kind == .freeShipping }, "\(freeship)")
        let noFreeship = SGAIReplyValidator.validate(
            reply: "Dạ shop không freeship ạ", catalog: catalog)
        XCTAssertFalse(noFreeship.contains { $0.kind == .freeShipping }, "\(noFreeship)")
    }

    func testFeeWithCommaThousands() {
        let catalog = SGShopCatalog(
            products: [SGProduct(id: "ao", name: "Áo", priceVND: 250_000, stock: 1)],
            knownFeesVND: [25_000])
        let issues = SGAIReplyValidator.validate(
            reply: "Dạ áo 250.000đ, phí ship 250,000đ ạ", catalog: catalog)
        XCTAssertTrue(issues.contains { $0.kind == .fee }, "\(issues)")
    }

    func testEndpointQueryAndGeminiModelInjectionRejected() {
        let query = SGAIConfig(
            provider: .custom, model: "m",
            endpoint: "https://gateway.example.com/v1?key=secret")
        XCTAssertThrowsError(try SGAIHTTPRequestBuilder.endpointURL(config: query))
        let gemini = SGAIConfig(provider: .gemini, model: "../../admin")
        XCTAssertThrowsError(try SGAIHTTPRequestBuilder.endpointURL(config: gemini))
        let emptyModel = SGAIConfig(provider: .openAI, model: "  ")
        XCTAssertThrowsError(try SGAIHTTPRequestBuilder.makeRequest(
            config: emptyModel, prompt: "hi", apiKey: "key"))
    }

    func testParseResponseErrorObjectAndTruncation() {
        XCTAssertThrowsError(try SGAIHTTPRequestBuilder.parseResponse(
            provider: .openAI,
            data: Data(#"{"error":{"message":"quota"}}"#.utf8), statusCode: 200))
        XCTAssertThrowsError(try SGAIHTTPRequestBuilder.parseResponse(
            provider: .openAI,
            data: Data(#"{"choices":[{"finish_reason":"length","message":{"content":"dở"}}]}"#.utf8),
            statusCode: 200))
        XCTAssertThrowsError(try SGAIHTTPRequestBuilder.parseResponse(
            provider: .gemini,
            data: Data(#"{"candidates":[{"finishReason":"MAX_TOKENS","content":{"parts":[{"text":"dở"}]}}]}"#.utf8),
            statusCode: 200))
    }
}
