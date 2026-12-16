import XCTest
@testable import SGBusinessCore

final class EncryptedBackupTests: XCTestCase {
    private func sampleBackup() -> SGBusinessBackup {
        SGBusinessBackup(
            exportedAt: Date(timeIntervalSince1970: 1_700_000_000),
            accounts: [
                SGBusinessAccount(
                    key: SGAccountKey(platform: .zalo, localAccountID: "shop-zalo"),
                    displayName: "Shop Zalo",
                    proxyID: "proxy-ref-only"
                ),
                SGBusinessAccount(
                    key: SGAccountKey(platform: .facebookPage, localAccountID: "page-1"),
                    displayName: "Fanpage"
                ),
            ],
            customers: [
                SGCustomer(displayName: "Lan Anh", phone: "0901234567", tags: ["VIP"]),
                SGCustomer(displayName: "Khách từ chối", optedOut: true),
            ],
            flags: SGFeatureFlags(automation: true, aiAutoReply: true)
        )
    }

    func testEncryptedBackupRoundTripPreviewAndMetadata() throws {
        let backup = sampleBackup()
        let data = try backup.encryptedExport(
            password: "mat-khau-sao-luu",
            iterations: SGBusinessBackup.minimumKDFIterations,
            createdAt: Date(timeIntervalSince1970: 1_700_000_100)
        )

        let text = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(text.contains("Lan Anh"))
        XCTAssertFalse(text.contains("0901234567"))
        XCTAssertFalse(text.contains("mat-khau-sao-luu"))

        let metadata = try SGBusinessBackup.inspectEncrypted(data)
        XCTAssertEqual(metadata.version, 1)
        XCTAssertEqual(metadata.kdfAlgorithm, "PBKDF2-HMAC-SHA256")
        XCTAssertEqual(metadata.kdfIterations, SGBusinessBackup.minimumKDFIterations)
        XCTAssertEqual(metadata.cipherAlgorithm, "ChaCha20-Poly1305")

        let preview = try SGBusinessBackup.previewEncrypted(data, password: "mat-khau-sao-luu")
        XCTAssertEqual(preview.accountCount, 2)
        XCTAssertEqual(preview.customerCount, 2)
        XCTAssertEqual(preview.accountCountByPlatform[.zalo], 1)
        XCTAssertEqual(preview.accountCountByPlatform[.facebookPage], 1)
        XCTAssertEqual(preview.optedOutCustomerCount, 1)
        XCTAssertTrue(preview.automationEnabled)
        XCTAssertTrue(preview.excludesSecrets)

        let restored = try SGBusinessBackup.importEncrypted(data, password: "mat-khau-sao-luu")
        XCTAssertEqual(restored.accounts.count, 2)
        XCTAssertEqual(restored.customers.first?.displayName, "Lan Anh")
        XCTAssertTrue(restored.flags.aiAutoReply)
    }

    func testWrongPasswordAndTamperingFailClearly() throws {
        let data = try sampleBackup().encryptedExport(
            password: "mat-khau-dung",
            iterations: SGBusinessBackup.minimumKDFIterations
        )

        XCTAssertThrowsError(try SGBusinessBackup.importEncrypted(data, password: "mat-khau-sai")) { error in
            XCTAssertEqual(error as? SGEncryptedBackupError, .wrongPasswordOrCorrupted)
        }

        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [String: Any]
        )
        var cipher = try XCTUnwrap(object["cipher"] as? [String: Any])
        var ciphertext = try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(cipher["ciphertext"] as? String)))
        ciphertext[0] ^= 0xff
        cipher["ciphertext"] = ciphertext.base64EncodedString()
        object["cipher"] = cipher
        let tampered = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])

        XCTAssertThrowsError(try SGBusinessBackup.importEncrypted(tampered, password: "mat-khau-dung")) { error in
            XCTAssertEqual(error as? SGEncryptedBackupError, .wrongPasswordOrCorrupted)
        }
    }

    func testHeaderTamperingAndInvalidFilesFail() throws {
        let data = try sampleBackup().encryptedExport(
            password: "mat-khau-dung",
            iterations: SGBusinessBackup.minimumKDFIterations
        )
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var kdf = try XCTUnwrap(object["kdf"] as? [String: Any])
        kdf["iterations"] = SGBusinessBackup.minimumKDFIterations + 1
        object["kdf"] = kdf
        let tamperedHeader = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])

        XCTAssertThrowsError(
            try SGBusinessBackup.importEncrypted(tamperedHeader, password: "mat-khau-dung")
        ) { error in
            XCTAssertEqual(error as? SGEncryptedBackupError, .wrongPasswordOrCorrupted)
        }
        XCTAssertThrowsError(try SGBusinessBackup.inspectEncrypted(Data("not-json".utf8))) { error in
            XCTAssertEqual(error as? SGEncryptedBackupError, .invalidFormat)
        }
        XCTAssertThrowsError(try sampleBackup().encryptedExport(password: "ngan")) { error in
            XCTAssertEqual(
                error as? SGEncryptedBackupError,
                .passwordTooShort(minimum: SGBusinessBackup.minimumBackupPasswordLength)
            )
        }
    }

    func testPureCryptoVectors() {
        XCTAssertEqual(
            SGBackupCrypto.sha256(Data("abc".utf8)).map { String(format: "%02x", $0) }.joined(),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        )
        XCTAssertEqual(
            SGBackupCrypto.pbkdf2SHA256(
                password: Data("password".utf8),
                salt: Data("salt".utf8),
                iterations: 1,
                keyByteCount: 32
            ).map { String(format: "%02x", $0) }.joined(),
            "120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b"
        )

        // RFC 8439 AEAD test vector.
        let key = Data((0x80...0x9f).map { UInt8($0) })
        let nonce = Data([0x07, 0x00, 0x00, 0x00, 0x40, 0x41, 0x42, 0x43, 0x44, 0x45, 0x46, 0x47])
        let aad = Data([0x50, 0x51, 0x52, 0x53, 0xc0, 0xc1, 0xc2, 0xc3, 0xc4, 0xc5, 0xc6, 0xc7])
        let plaintext = Data(
            "Ladies and Gentlemen of the class of '99: If I could offer you only one tip for the future, sunscreen would be it.".utf8
        )
        let sealed = SGBackupCrypto.pureSealChaChaPoly(
            plaintext: plaintext,
            key: key,
            nonce: nonce,
            aad: aad
        )
        XCTAssertEqual(
            sealed.tag.map { String(format: "%02x", $0) }.joined(),
            "1ae10b594f09e26a7e902ecbd0600691"
        )
        XCTAssertEqual(
            SGBackupCrypto.pureOpenChaChaPoly(
                ciphertext: sealed.ciphertext,
                tag: sealed.tag,
                key: key,
                nonce: nonce,
                aad: aad
            ),
            plaintext
        )
    }
}
