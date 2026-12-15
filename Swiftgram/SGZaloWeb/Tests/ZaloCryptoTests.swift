import XCTest
@testable import SGZaloWeb

/// Vector kiểm chứng độc lập: RFC 1321 (MD5), FIPS-197/NIST SP 800-38A
/// (AES-CBC), node:crypto AES-256-GCM + zlib (sự kiện), openssl AES-256-CBC
/// (ParamsEncryptor/secretKey), hashlib (signkey/imei).
final class ZaloCryptoTests: XCTestCase {
    func testMD5Vectors() {
        XCTAssertEqual(SGZaloMD5.hex(""), "d41d8cd98f00b204e9800998ecf8427e")
        XCTAssertEqual(SGZaloMD5.hex("abc"), "900150983cd24fb0d6963f7d28e17f72")
        XCTAssertEqual(
            SGZaloMD5.hex("The quick brown fox jumps over the lazy dog"),
            "9e107d9d372bb6826bd81d3542a419d6")
        XCTAssertEqual(
            SGZaloMD5.hex(String(repeating: "a", count: 1000)),
            "cabe45dcc9ae5b66ba86600cca6b8ba8")
    }

    func testAESCBCKnownVector() throws {
        // NIST SP 800-38A F.2.1 AES-128 CBC, khối đầu; PKCS7 thêm khối đệm.
        let key = Data([0x2b, 0x7e, 0x15, 0x16, 0x28, 0xae, 0xd2, 0xa6,
                        0xab, 0xf7, 0x15, 0x88, 0x09, 0xcf, 0x4f, 0x3c])
        // IV của vector khác 0 nên kiểm tra qua round-trip + khối AES thuần:
        let schedule = try SGZaloAES.expandKey([UInt8](key))
        let block: [UInt8] = [0x32, 0x43, 0xf6, 0xa8, 0x88, 0x5a, 0x30, 0x8d,
                              0x31, 0x31, 0x98, 0xa2, 0xe0, 0x37, 0x07, 0x34]
        let encrypted = SGZaloAES.encryptBlock(block, schedule: schedule)
        XCTAssertEqual(
            encrypted.map { String(format: "%02x", $0) }.joined(),
            "3925841d02dc09fbdc118597196a0b32") // FIPS-197 Appendix B
        XCTAssertEqual(SGZaloAES.decryptBlock(encrypted, schedule: schedule), block)

        let plain = Data("{\"message\":\"hi\",\"clientId\":1}".utf8)
        let cipher = try SGZaloAES.cbcEncrypt(plain, key: key)
        XCTAssertEqual(try SGZaloAES.cbcDecrypt(cipher, key: key), plain)
        XCTAssertThrowsError(try SGZaloAES.cbcEncrypt(plain, key: Data([1, 2, 3])))
        XCTAssertThrowsError(try SGZaloAES.cbcDecrypt(Data([1, 2, 3]), key: key))
    }

    func testParamsEncryptorVector() throws {
        let encryptor = try SGZaloParamsEncryptor(
            type: 30,
            imei: "11111111-2222-3333-4444-555555555555-abcdef",
            firstLaunchTime: 1_700_000_000_000,
            zcidExt: "a1b2c3d4")
        XCTAssertEqual(
            encryptor.zcid,
            "703CEE00A7F1D1ABE05D5C50E27DCFFF5ED89E63EAA7D3E01E9CF0AC2D0BA596B"
                + "F9E761872DF3E657CF02D2D32ABD5775CFF39A87185B4AD7266E44D0A1846E1")
        XCTAssertEqual(encryptor.encryptKey, "2C43164673E0AFDAE555168AD462D451")
        XCTAssertEqual(encryptor.getParams()["enc_ver"], "v2")

        let json = Data(
            "{\"computer_name\":\"Web\",\"imei\":\"x\",\"language\":\"vi\",\"ts\":1700000000000}".utf8)
        let params = try encryptor.encryptData(json)
        XCTAssertEqual(
            params,
            "VhUnNi7cq1bZJkhgLmpDmVSuu3et/dO2mH/XbLojEUIqQ1XHL2o//c0+EV2VjwNEc"
                + "FtrqV1FPnjnisuM3uwvCrFaIEKuuFV0unhUYV067yQ=")
        XCTAssertEqual(try encryptor.decryptData(params), json)
    }

    func testSignKeyAndIMEI() throws {
        let encryptor = try SGZaloParamsEncryptor(
            type: 30,
            imei: "11111111-2222-3333-4444-555555555555-abcdef",
            firstLaunchTime: 1_700_000_000_000,
            zcidExt: "a1b2c3d4")
        var params = encryptor.getParams()
        params["params"] = "VhUnNi7cq1bZJkhgLmpDmVSuu3et/dO2mH/XbLojEUIqQ1XHL2o//c0+EV2VjwNEc"
            + "FtrqV1FPnjnisuM3uwvCrFaIEKuuFV0unhUYV067yQ="
        XCTAssertEqual(
            SGZaloSignKey.sign(type: "getlogininfo", params: params),
            "7a272f7ed7932773340d9f7f10776a9a")
        let uuid = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
        XCTAssertEqual(
            SGZaloSignKey.imei(userAgent: "Mozilla/5.0", uuid: uuid),
            "11111111-2222-3333-4444-555555555555-0e3c1d553071f45ae73c51aa46fc11d8")
    }

    func testSecretKeyParamsVector() throws {
        let crypto = SGZaloWebCrypto()
        let secretKey = "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8="
        let json = Data("{\"message\":\"hi\",\"clientId\":1}".utf8)
        let params = try crypto.encryptParams(json, secretKeyBase64: secretKey)
        XCTAssertEqual(params, "zDX1CkbOFjPu/NKuQdt+xzX9GLfjzuUgV/hrluHvSj8=")
        XCTAssertEqual(try crypto.decryptResponse(params, secretKeyBase64: secretKey), json)
        // Response URL-encoded cũng giải được (zca-js decodeURIComponent).
        let encoded = params.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? params
        XCTAssertEqual(try crypto.decryptResponse(encoded, secretKeyBase64: secretKey), json)
        XCTAssertThrowsError(try crypto.encryptParams(json, secretKeyBase64: "!!!"))
    }

    func testDecryptEventTypes() throws {
        let crypto = SGZaloWebCrypto()
        let cipherKey = "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8="

        XCTAssertEqual(
            try crypto.decryptEvent(data: "{\"a\":1}", encryptType: 0, cipherKeyBase64: nil),
            Data("{\"a\":1}".utf8))
        XCTAssertEqual(
            try crypto.decryptEvent(
                data: "eJyrVkpUsjKsBQAIKgIJ", encryptType: 1, cipherKeyBase64: nil),
            Data("{\"a\":1}".utf8))
        XCTAssertEqual(
            try crypto.decryptEvent(
                data: "EBESExQVFhcYGRobHB0eHyAhIiMkJSYnKCkqKywtLi/yxpE2LVx1gD25FMexkS1S"
                    + "JCn11L2AkLmekk9IEqV+HPmCF6ee73geLuyrcFvnO5fPdXGPZ/kTOIJToFyMfN7+kg==",
                encryptType: 2, cipherKeyBase64: cipherKey),
            Data("{\"msgs\":[{\"msgId\":\"123\",\"content\":\"hello\"}]}".utf8))
        XCTAssertEqual(
            try crypto.decryptEvent(
                data: "EBESExQVFhcYGRobHB0eHyAhIiMkJSYnKCkqKywtLi/xeFULxUtP3R5u4xKycuhS"
                    + "L6cjVVVqQSgwgTs=",
                encryptType: 3, cipherKeyBase64: cipherKey),
            Data("{\"ok\":true}".utf8))
    }

    func testDecryptEventRejectsTampering() {
        let crypto = SGZaloWebCrypto()
        let cipherKey = "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8="
        var blob = Data(base64Encoded:
            "EBESExQVFhcYGRobHB0eHyAhIiMkJSYnKCkqKywtLi/xeFULxUtP3R5u4xKycuhSL6cjVVVqQSgwgTs=")!
        blob[40] ^= 0xFF
        XCTAssertThrowsError(try crypto.decryptEvent(
            data: blob.base64EncodedString(), encryptType: 3, cipherKeyBase64: cipherKey)) {
            XCTAssertEqual($0 as? SGZaloCryptoError, .authenticationFailed)
        }
        XCTAssertThrowsError(try crypto.decryptEvent(
            data: "eJyrVkpUsjKsBQAIKgIJ", encryptType: 2, cipherKeyBase64: nil)) {
            XCTAssertEqual($0 as? SGZaloCryptoError, .missingCipherKey)
        }
        XCTAssertThrowsError(try crypto.decryptEvent(
            data: "x", encryptType: 9, cipherKeyBase64: nil)) {
            XCTAssertEqual($0 as? SGZaloCryptoError, .invalidEncryptType(9))
        }
        XCTAssertThrowsError(try crypto.decryptEvent(
            data: "!!!", encryptType: 1, cipherKeyBase64: nil))
    }

    func testInflateDynamicAndStoredBlocks() throws {
        // zlib dynamic Huffman (node zlib.deflateSync mức mặc định, dữ liệu lặp).
        let compressed = Data(base64Encoded:
            "eJyrVsotTi9WsoquBjE8U5SslAyNjJV0lJLz80pS80qUrJQyUnNy8pVqY2sBOH0OKg==")!
        XCTAssertEqual(
            try SGZaloInflate.inflate(compressed),
            Data("{\"msgs\":[{\"msgId\":\"123\",\"content\":\"hello\"}]}".utf8))
        // Stored block: zlib header 78 01, LEN/NLEN, dữ liệu thô.
        var stored = Data([0x78, 0x01, 0x01, 0x05, 0x00, 0xFA, 0xFF])
        stored.append(Data("hello".utf8))
        XCTAssertEqual(try SGZaloInflate.inflate(stored), Data("hello".utf8))
        XCTAssertThrowsError(try SGZaloInflate.inflate(Data([0x78, 0x9C, 0xFF, 0xFF])))
    }
}
