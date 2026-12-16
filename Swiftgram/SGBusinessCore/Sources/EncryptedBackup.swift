import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

/// Lỗi sao lưu mã hoá. Sai mật khẩu và dữ liệu bị sửa/hỏng cho cùng một lỗi
/// xác thực để không lộ thông tin giúp dò mật khẩu.
public enum SGEncryptedBackupError: Error, Equatable, Sendable, LocalizedError {
    case emptyPassword
    case passwordTooShort(minimum: Int)
    case invalidFormat
    case unsupportedVersion(Int)
    case unsupportedAlgorithm(String)
    case corruptedData
    case wrongPasswordOrCorrupted
    case payloadTooLarge
    case invalidBackupPayload

    public var errorDescription: String? {
        switch self {
        case .emptyPassword:
            return "Chưa nhập mật khẩu sao lưu."
        case .passwordTooShort(let minimum):
            return "Mật khẩu sao lưu cần ít nhất \(minimum) ký tự."
        case .invalidFormat:
            return "File không phải sao lưu mã hoá của Business Suite."
        case .unsupportedVersion(let version):
            return "Phiên bản sao lưu mã hoá \(version) chưa được hỗ trợ."
        case .unsupportedAlgorithm(let algorithm):
            return "Thuật toán sao lưu \(algorithm) chưa được hỗ trợ."
        case .corruptedData:
            return "File sao lưu bị hỏng hoặc thiếu dữ liệu."
        case .wrongPasswordOrCorrupted:
            return "Sai mật khẩu hoặc file sao lưu đã bị hỏng/bị sửa."
        case .payloadTooLarge:
            return "File sao lưu vượt quá giới hạn kích thước an toàn."
        case .invalidBackupPayload:
            return "Nội dung sao lưu không đúng định dạng Business Suite."
        }
    }
}

/// Thông tin đọc được trước khi nhập mật khẩu. Không chứa số khách/tài khoản.
public struct SGEncryptedBackupMetadata: Equatable, Sendable {
    public var version: Int
    public var createdAt: Date
    public var kdfAlgorithm: String
    public var kdfIterations: Int
    public var cipherAlgorithm: String
    public var encryptedByteCount: Int
}

/// Xem trước sau khi giải mã, trước khi người dùng xác nhận khôi phục.
/// `backup` chứa tài khoản/khách/cờ/đơn/lịch/catalog/VietQR; không chứa
/// token, cookie, mật khẩu proxy hay API key.
public struct SGEncryptedBackupPreview: Sendable {
    public var metadata: SGEncryptedBackupMetadata
    public var exportedAt: Date
    public var accountCount: Int
    public var customerCount: Int
    public var accountCountByPlatform: [SGPlatform: Int]
    public var optedOutCustomerCount: Int
    public var orderCount: Int
    public var paymentCount: Int
    public var shipmentCount: Int
    public var appointmentCount: Int
    public var productCount: Int
    public var hasBankAccount: Bool
    public var automationEnabled: Bool
    public var killSwitchEnabled: Bool
    public var excludesSecrets: Bool
    public var backup: SGBusinessBackup
}

private struct SGEncryptedBackupEnvelope: Codable {
    struct KDF: Codable {
        var algorithm: String
        var iterations: Int
        var salt: String
    }
    struct Cipher: Codable {
        var algorithm: String
        var nonce: String
        var ciphertext: String
        var tag: String
    }

    var format: String
    var version: Int
    var createdAt: Date
    var kdf: KDF
    var cipher: Cipher
}

public extension SGBusinessBackup {
    static let encryptedFormat = "swiftgram-business-encrypted-backup"
    static let encryptedVersion = 1
    static let defaultKDFIterations = 600_000
    static let minimumKDFIterations = 100_000
    static let maximumKDFIterations = 2_000_000
    static let minimumBackupPasswordLength = 8
    static let maximumEncryptedBackupBytes = 25 * 1024 * 1024
    static let maximumPlainBackupBytes = 20 * 1024 * 1024

    /// Xuất sao lưu mã hoá bằng mật khẩu.
    ///
    /// KDF: PBKDF2-HMAC-SHA256, salt ngẫu nhiên 16 byte.
    /// Cipher: ChaCha20-Poly1305 (CryptoKit trên Apple; bản thuần tương thích
    /// trên Linux), nonce ngẫu nhiên 12 byte. Header được gắn làm AAD nên sửa
    /// version/iterations/salt/nonce/thời gian đều làm xác thực thất bại.
    func encryptedExport(
        password: String,
        iterations: Int = SGBusinessBackup.defaultKDFIterations,
        createdAt: Date = Date()
    ) throws -> Data {
        guard !password.isEmpty else { throw SGEncryptedBackupError.emptyPassword }
        guard password.count >= Self.minimumBackupPasswordLength else {
            throw SGEncryptedBackupError.passwordTooShort(minimum: Self.minimumBackupPasswordLength)
        }
        guard (Self.minimumKDFIterations...Self.maximumKDFIterations).contains(iterations) else {
            throw SGEncryptedBackupError.corruptedData
        }
        let plaintext = try encoded()
        guard plaintext.count <= Self.maximumPlainBackupBytes else {
            throw SGEncryptedBackupError.payloadTooLarge
        }

        let salt = SGBackupCrypto.randomBytes(count: 16)
        let nonce = SGBackupCrypto.randomBytes(count: 12)
        let aad = Self.additionalAuthenticatedData(
            version: Self.encryptedVersion,
            createdAt: createdAt,
            iterations: iterations,
            salt: salt,
            nonce: nonce
        )
        let key = SGBackupCrypto.pbkdf2SHA256(
            password: Data(password.utf8),
            salt: salt,
            iterations: iterations,
            keyByteCount: 32
        )
        let sealed = try SGBackupCrypto.sealChaChaPoly(
            plaintext: plaintext,
            key: key,
            nonce: nonce,
            aad: aad
        )
        let envelope = SGEncryptedBackupEnvelope(
            format: Self.encryptedFormat,
            version: Self.encryptedVersion,
            createdAt: createdAt,
            kdf: .init(
                algorithm: "PBKDF2-HMAC-SHA256",
                iterations: iterations,
                salt: salt.base64EncodedString()
            ),
            cipher: .init(
                algorithm: "ChaCha20-Poly1305",
                nonce: nonce.base64EncodedString(),
                ciphertext: sealed.ciphertext.base64EncodedString(),
                tag: sealed.tag.base64EncodedString()
            )
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(envelope)
        guard data.count <= Self.maximumEncryptedBackupBytes else {
            throw SGEncryptedBackupError.payloadTooLarge
        }
        return data
    }

    /// Đọc metadata mà không cần mật khẩu và không lộ nội dung sao lưu.
    static func inspectEncrypted(_ data: Data) throws -> SGEncryptedBackupMetadata {
        let envelope = try decodeEnvelope(data)
        return metadata(from: envelope, encryptedByteCount: data.count)
    }

    /// Giải mã và trả bản xem trước để UI hỏi xác nhận trước khi khôi phục.
    static func previewEncrypted(_ data: Data, password: String) throws -> SGEncryptedBackupPreview {
        let backup = try importEncrypted(data, password: password)
        let metadata = try inspectEncrypted(data)
        var byPlatform: [SGPlatform: Int] = [:]
        for account in backup.accounts {
            byPlatform[account.key.platform, default: 0] += 1
        }
        return SGEncryptedBackupPreview(
            metadata: metadata,
            exportedAt: backup.exportedAt,
            accountCount: backup.accounts.count,
            customerCount: backup.customers.count,
            accountCountByPlatform: byPlatform,
            optedOutCustomerCount: backup.customers.filter(\.optedOut).count,
            orderCount: backup.orders.count,
            paymentCount: backup.payments.count,
            shipmentCount: backup.shipments.count,
            appointmentCount: backup.appointments.count,
            productCount: backup.catalog.products.count,
            hasBankAccount: backup.bankAccount?.isConfigured ?? false,
            automationEnabled: backup.flags.automation,
            killSwitchEnabled: backup.flags.killSwitch,
            excludesSecrets: true,
            backup: backup
        )
    }

    /// Nhập sao lưu mã hoá. Chỉ trả dữ liệu sau khi xác thực toàn vẹn thành công.
    static func importEncrypted(_ data: Data, password: String) throws -> SGBusinessBackup {
        guard !password.isEmpty else { throw SGEncryptedBackupError.emptyPassword }
        let envelope = try decodeEnvelope(data)
        guard let salt = Data(base64Encoded: envelope.kdf.salt),
              let nonce = Data(base64Encoded: envelope.cipher.nonce),
              let ciphertext = Data(base64Encoded: envelope.cipher.ciphertext),
              let tag = Data(base64Encoded: envelope.cipher.tag) else {
            throw SGEncryptedBackupError.corruptedData
        }
        guard (16...32).contains(salt.count), nonce.count == 12, tag.count == 16 else {
            throw SGEncryptedBackupError.corruptedData
        }
        guard ciphertext.count <= maximumPlainBackupBytes else {
            throw SGEncryptedBackupError.payloadTooLarge
        }
        let aad = additionalAuthenticatedData(
            version: envelope.version,
            createdAt: envelope.createdAt,
            iterations: envelope.kdf.iterations,
            salt: salt,
            nonce: nonce
        )
        let key = SGBackupCrypto.pbkdf2SHA256(
            password: Data(password.utf8),
            salt: salt,
            iterations: envelope.kdf.iterations,
            keyByteCount: 32
        )
        let plaintext: Data
        do {
            plaintext = try SGBackupCrypto.openChaChaPoly(
                ciphertext: ciphertext,
                tag: tag,
                key: key,
                nonce: nonce,
                aad: aad
            )
        } catch {
            throw SGEncryptedBackupError.wrongPasswordOrCorrupted
        }
        do {
            return try decoded(plaintext)
        } catch {
            throw SGEncryptedBackupError.invalidBackupPayload
        }
    }

    private static func decodeEnvelope(_ data: Data) throws -> SGEncryptedBackupEnvelope {
        guard data.count <= maximumEncryptedBackupBytes else {
            throw SGEncryptedBackupError.payloadTooLarge
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let envelope: SGEncryptedBackupEnvelope
        do {
            envelope = try decoder.decode(SGEncryptedBackupEnvelope.self, from: data)
        } catch {
            throw SGEncryptedBackupError.invalidFormat
        }
        guard envelope.format == encryptedFormat else {
            throw SGEncryptedBackupError.invalidFormat
        }
        guard envelope.version == encryptedVersion else {
            throw SGEncryptedBackupError.unsupportedVersion(envelope.version)
        }
        guard envelope.kdf.algorithm == "PBKDF2-HMAC-SHA256" else {
            throw SGEncryptedBackupError.unsupportedAlgorithm(envelope.kdf.algorithm)
        }
        guard envelope.cipher.algorithm == "ChaCha20-Poly1305" else {
            throw SGEncryptedBackupError.unsupportedAlgorithm(envelope.cipher.algorithm)
        }
        guard (minimumKDFIterations...maximumKDFIterations).contains(envelope.kdf.iterations) else {
            throw SGEncryptedBackupError.corruptedData
        }
        return envelope
    }

    private static func metadata(
        from envelope: SGEncryptedBackupEnvelope,
        encryptedByteCount: Int
    ) -> SGEncryptedBackupMetadata {
        SGEncryptedBackupMetadata(
            version: envelope.version,
            createdAt: envelope.createdAt,
            kdfAlgorithm: envelope.kdf.algorithm,
            kdfIterations: envelope.kdf.iterations,
            cipherAlgorithm: envelope.cipher.algorithm,
            encryptedByteCount: encryptedByteCount
        )
    }

    private static func additionalAuthenticatedData(
        version: Int,
        createdAt: Date,
        iterations: Int,
        salt: Data,
        nonce: Data
    ) -> Data {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        let value = [
            encryptedFormat,
            String(version),
            formatter.string(from: createdAt),
            "PBKDF2-HMAC-SHA256",
            String(iterations),
            salt.base64EncodedString(),
            "ChaCha20-Poly1305",
            nonce.base64EncodedString(),
        ].joined(separator: "|")
        return Data(value.utf8)
    }
}

// MARK: - Crypto primitives

enum SGBackupCrypto {
    struct Sealed {
        var ciphertext: Data
        var tag: Data
    }

    static func randomBytes(count: Int) -> Data {
        var generator = SystemRandomNumberGenerator()
        return Data((0..<count).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
    }

    static func pbkdf2SHA256(password: Data, salt: Data, iterations: Int, keyByteCount: Int) -> Data {
        precondition(iterations > 0 && keyByteCount > 0)
        var derived = Data()
        let hmacContext = SGHMACSHA256Context(key: password)
        var blockIndex: UInt32 = 1
        while derived.count < keyByteCount {
            var blockSalt = salt
            blockSalt.append(UInt8((blockIndex >> 24) & 0xff))
            blockSalt.append(UInt8((blockIndex >> 16) & 0xff))
            blockSalt.append(UInt8((blockIndex >> 8) & 0xff))
            blockSalt.append(UInt8(blockIndex & 0xff))
            var u = hmacContext.authenticate(blockSalt)
            var block = [UInt8](u)
            if iterations > 1 {
                for _ in 1..<iterations {
                    u = hmacContext.authenticate(u)
                    for index in block.indices {
                        block[index] ^= u[index]
                    }
                }
            }
            derived.append(contentsOf: block)
            blockIndex += 1
        }
        return Data(derived.prefix(keyByteCount))
    }

    static func sealChaChaPoly(plaintext: Data, key: Data, nonce: Data, aad: Data) throws -> Sealed {
        #if canImport(CryptoKit)
        let sealed = try ChaChaPoly.seal(
            plaintext,
            using: SymmetricKey(data: key),
            nonce: ChaChaPoly.Nonce(data: nonce),
            authenticating: aad
        )
        return Sealed(ciphertext: sealed.ciphertext, tag: sealed.tag)
        #else
        return pureSealChaChaPoly(plaintext: plaintext, key: key, nonce: nonce, aad: aad)
        #endif
    }

    static func openChaChaPoly(ciphertext: Data, tag: Data, key: Data, nonce: Data, aad: Data) throws -> Data {
        #if canImport(CryptoKit)
        let box = try ChaChaPoly.SealedBox(
            nonce: ChaChaPoly.Nonce(data: nonce),
            ciphertext: ciphertext,
            tag: tag
        )
        return try ChaChaPoly.open(box, using: SymmetricKey(data: key), authenticating: aad)
        #else
        guard let plaintext = pureOpenChaChaPoly(
            ciphertext: ciphertext,
            tag: tag,
            key: key,
            nonce: nonce,
            aad: aad
        ) else {
            throw SGEncryptedBackupError.wrongPasswordOrCorrupted
        }
        return plaintext
        #endif
    }

    static func hmacSHA256(key: Data, message: Data) -> Data {
        #if canImport(CryptoKit)
        let mac = HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: key))
        return Data(mac)
        #else
        return SGHMACSHA256Context(key: key).authenticate(message)
        #endif
    }

    // Pure implementations are internal for vector tests and Linux fallback.

    static func pureSealChaChaPoly(plaintext: Data, key: Data, nonce: Data, aad: Data) -> Sealed {
        let polyKey = Data(chacha20Block(key: key, nonce: nonce, counter: 0).prefix(32))
        let ciphertext = chacha20Crypt(data: plaintext, key: key, nonce: nonce, initialCounter: 1)
        let tag = poly1305Tag(key: polyKey, aad: aad, ciphertext: ciphertext)
        return Sealed(ciphertext: ciphertext, tag: tag)
    }

    static func pureOpenChaChaPoly(
        ciphertext: Data,
        tag: Data,
        key: Data,
        nonce: Data,
        aad: Data
    ) -> Data? {
        let polyKey = Data(chacha20Block(key: key, nonce: nonce, counter: 0).prefix(32))
        let expected = poly1305Tag(key: polyKey, aad: aad, ciphertext: ciphertext)
        guard constantTimeEqual(expected, tag) else { return nil }
        return chacha20Crypt(data: ciphertext, key: key, nonce: nonce, initialCounter: 1)
    }

    static func constantTimeEqual(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var difference: UInt8 = 0
        for index in lhs.indices {
            difference |= lhs[index] ^ rhs[index]
        }
        return difference == 0
    }

    static func sha256(
        _ data: Data,
        initialHash: [UInt32] = [
            0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
            0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
        ],
        processedByteCount: Int = 0
    ) -> Data {
        var hash = initialHash
        var message = [UInt8](data)
        let bitLength = UInt64(processedByteCount + message.count) * 8
        message.append(0x80)
        while (processedByteCount + message.count) % 64 != 56 {
            message.append(0)
        }
        for shift in stride(from: 56, through: 0, by: -8) {
            message.append(UInt8((bitLength >> UInt64(shift)) & 0xff))
        }
        for chunkStart in stride(from: 0, to: message.count, by: 64) {
            hash = sha256Compress(hash: hash, block: Array(message[chunkStart..<(chunkStart + 64)]))
        }
        var result = Data()
        for value in hash {
            result.append(UInt8((value >> 24) & 0xff))
            result.append(UInt8((value >> 16) & 0xff))
            result.append(UInt8((value >> 8) & 0xff))
            result.append(UInt8(value & 0xff))
        }
        return result
    }

    private static func sha256Compress(hash inputHash: [UInt32], block: [UInt8]) -> [UInt32] {
        let constants: [UInt32] = [
            0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
            0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
            0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
            0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
            0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
            0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
            0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
            0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
        ]
        var hash = inputHash
        let message = block

        func rotateRight(_ value: UInt32, _ amount: UInt32) -> UInt32 {
            (value >> amount) | (value << (32 - amount))
        }

        do {
            let chunkStart = 0
            var words = [UInt32](repeating: 0, count: 64)
            for index in 0..<16 {
                let offset = chunkStart + index * 4
                words[index] = (UInt32(message[offset]) << 24)
                    | (UInt32(message[offset + 1]) << 16)
                    | (UInt32(message[offset + 2]) << 8)
                    | UInt32(message[offset + 3])
            }
            for index in 16..<64 {
                let s0 = rotateRight(words[index - 15], 7) ^ rotateRight(words[index - 15], 18) ^ (words[index - 15] >> 3)
                let s1 = rotateRight(words[index - 2], 17) ^ rotateRight(words[index - 2], 19) ^ (words[index - 2] >> 10)
                words[index] = words[index - 16] &+ s0 &+ words[index - 7] &+ s1
            }
            var a = hash[0], b = hash[1], c = hash[2], d = hash[3]
            var e = hash[4], f = hash[5], g = hash[6], h = hash[7]
            for index in 0..<64 {
                let s1 = rotateRight(e, 6) ^ rotateRight(e, 11) ^ rotateRight(e, 25)
                let choose = (e & f) ^ (~e & g)
                let temp1 = h &+ s1 &+ choose &+ constants[index] &+ words[index]
                let s0 = rotateRight(a, 2) ^ rotateRight(a, 13) ^ rotateRight(a, 22)
                let majority = (a & b) ^ (a & c) ^ (b & c)
                let temp2 = s0 &+ majority
                h = g; g = f; f = e; e = d &+ temp1
                d = c; c = b; b = a; a = temp1 &+ temp2
            }
            hash[0] = hash[0] &+ a; hash[1] = hash[1] &+ b
            hash[2] = hash[2] &+ c; hash[3] = hash[3] &+ d
            hash[4] = hash[4] &+ e; hash[5] = hash[5] &+ f
            hash[6] = hash[6] &+ g; hash[7] = hash[7] &+ h
        }
        return hash
    }

    static func sha256State(afterBlock block: Data) -> [UInt32] {
        precondition(block.count == 64)
        return sha256Compress(
            hash: [
                0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
                0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
            ],
            block: [UInt8](block)
        )
    }

    private static func chacha20Crypt(data: Data, key: Data, nonce: Data, initialCounter: UInt32) -> Data {
        var result = Data()
        result.reserveCapacity(data.count)
        var counter = initialCounter
        var offset = 0
        while offset < data.count {
            let block = chacha20Block(key: key, nonce: nonce, counter: counter)
            let chunkCount = min(64, data.count - offset)
            for index in 0..<chunkCount {
                result.append(data[offset + index] ^ block[index])
            }
            offset += chunkCount
            counter &+= 1
        }
        return result
    }

    private static func chacha20Block(key: Data, nonce: Data, counter: UInt32) -> Data {
        func load32(_ data: Data, _ offset: Int) -> UInt32 {
            UInt32(data[offset])
                | (UInt32(data[offset + 1]) << 8)
                | (UInt32(data[offset + 2]) << 16)
                | (UInt32(data[offset + 3]) << 24)
        }
        var state: [UInt32] = [
            0x61707865, 0x3320646e, 0x79622d32, 0x6b206574,
            load32(key, 0), load32(key, 4), load32(key, 8), load32(key, 12),
            load32(key, 16), load32(key, 20), load32(key, 24), load32(key, 28),
            counter, load32(nonce, 0), load32(nonce, 4), load32(nonce, 8),
        ]
        let initial = state
        func quarterRound(_ a: Int, _ b: Int, _ c: Int, _ d: Int) {
            state[a] = state[a] &+ state[b]; state[d] ^= state[a]; state[d] = (state[d] << 16) | (state[d] >> 16)
            state[c] = state[c] &+ state[d]; state[b] ^= state[c]; state[b] = (state[b] << 12) | (state[b] >> 20)
            state[a] = state[a] &+ state[b]; state[d] ^= state[a]; state[d] = (state[d] << 8) | (state[d] >> 24)
            state[c] = state[c] &+ state[d]; state[b] ^= state[c]; state[b] = (state[b] << 7) | (state[b] >> 25)
        }
        for _ in 0..<10 {
            quarterRound(0, 4, 8, 12); quarterRound(1, 5, 9, 13)
            quarterRound(2, 6, 10, 14); quarterRound(3, 7, 11, 15)
            quarterRound(0, 5, 10, 15); quarterRound(1, 6, 11, 12)
            quarterRound(2, 7, 8, 13); quarterRound(3, 4, 9, 14)
        }
        var result = Data()
        for index in state.indices {
            let value = state[index] &+ initial[index]
            result.append(UInt8(value & 0xff))
            result.append(UInt8((value >> 8) & 0xff))
            result.append(UInt8((value >> 16) & 0xff))
            result.append(UInt8((value >> 24) & 0xff))
        }
        return result
    }

    private static func poly1305Tag(key: Data, aad: Data, ciphertext: Data) -> Data {
        var macData = Data()
        macData.append(aad)
        macData.append(Data(repeating: 0, count: (16 - aad.count % 16) % 16))
        macData.append(ciphertext)
        macData.append(Data(repeating: 0, count: (16 - ciphertext.count % 16) % 16))
        macData.append(littleEndian64(UInt64(aad.count)))
        macData.append(littleEndian64(UInt64(ciphertext.count)))
        return poly1305(message: macData, key: key)
    }

    private static func littleEndian64(_ value: UInt64) -> Data {
        Data((0..<8).map { UInt8((value >> UInt64($0 * 8)) & 0xff) })
    }

    /// Poly1305 with a small base-2^32 bignum. Backup payloads are bounded,
    /// and this path is only the Linux fallback; Apple uses CryptoKit.
    private static func poly1305(message: Data, key: Data) -> Data {
        var rBytes = [UInt8](key.prefix(16))
        rBytes[3] &= 15; rBytes[7] &= 15; rBytes[11] &= 15; rBytes[15] &= 15
        rBytes[4] &= 252; rBytes[8] &= 252; rBytes[12] &= 252
        let r = limbs(fromLittleEndian: rBytes)
        let s = [UInt8](key.suffix(16))
        var accumulator: [UInt64] = [0]

        var offset = 0
        while offset < message.count {
            let blockCount = min(16, message.count - offset)
            var block = [UInt8](message[offset..<(offset + blockCount)])
            block.append(1)
            accumulator = addLimbs(accumulator, limbs(fromLittleEndian: block))
            accumulator = moduloPoly1305Prime(multiplyLimbs(accumulator, r))
            offset += blockCount
        }

        var tag = [UInt8](repeating: 0, count: 16)
        var carry: UInt64 = 0
        for index in 0..<16 {
            let limbIndex = index / 4
            let limbByte = accumulator.indices.contains(limbIndex)
                ? UInt8((accumulator[limbIndex] >> UInt64((index % 4) * 8)) & 0xff)
                : 0
            let sum = UInt64(limbByte) + UInt64(s[index]) + carry
            tag[index] = UInt8(sum & 0xff)
            carry = sum >> 8
        }
        return Data(tag)
    }

    private static func limbs(fromLittleEndian bytes: [UInt8]) -> [UInt64] {
        var result: [UInt64] = []
        var offset = 0
        while offset < bytes.count {
            var limb: UInt64 = 0
            for index in 0..<4 where offset + index < bytes.count {
                limb |= UInt64(bytes[offset + index]) << UInt64(index * 8)
            }
            result.append(limb)
            offset += 4
        }
        return normalizedLimbs(result)
    }

    private static func normalizedLimbs(_ input: [UInt64]) -> [UInt64] {
        var result = input.isEmpty ? [0] : input
        var carry: UInt64 = 0
        for index in result.indices {
            let value = result[index] + carry
            result[index] = value & 0xffff_ffff
            carry = value >> 32
        }
        while carry > 0 {
            result.append(carry & 0xffff_ffff)
            carry >>= 32
        }
        while result.count > 1, result.last == 0 {
            result.removeLast()
        }
        return result
    }

    private static func addLimbs(_ lhs: [UInt64], _ rhs: [UInt64]) -> [UInt64] {
        var result = [UInt64](repeating: 0, count: max(lhs.count, rhs.count))
        for index in result.indices {
            result[index] = (lhs.indices.contains(index) ? lhs[index] : 0)
                + (rhs.indices.contains(index) ? rhs[index] : 0)
        }
        return normalizedLimbs(result)
    }

    private static func multiplyLimbs(_ lhs: [UInt64], _ rhs: [UInt64]) -> [UInt64] {
        var result = [UInt64](repeating: 0, count: lhs.count + rhs.count)
        for i in lhs.indices {
            var carry: UInt64 = 0
            for j in rhs.indices {
                let index = i + j
                let product = lhs[i] * rhs[j] + result[index] + carry
                result[index] = product & 0xffff_ffff
                carry = product >> 32
            }
            var index = i + rhs.count
            while carry > 0 {
                if index >= result.count { result.append(0) }
                let value = result[index] + carry
                result[index] = value & 0xffff_ffff
                carry = value >> 32
                index += 1
            }
        }
        return normalizedLimbs(result)
    }

    private static func moduloPoly1305Prime(_ input: [UInt64]) -> [UInt64] {
        var value = normalizedLimbs(input)
        // 2^130 ≡ 5 (mod 2^130 - 5).
        while bitLength(value) > 130 {
            let low = maskedLimbs(value, bitCount: 130)
            let high = shiftedRightLimbs(value, bitCount: 130)
            value = addLimbs(low, multiplyLimbs(high, [5]))
        }
        let prime: [UInt64] = [0xffff_ffff, 0xffff_ffff, 0xffff_ffff, 0xffff_ffff, 0x3]
        if compareLimbs(value, prime) >= 0 {
            value = subtractLimbs(value, prime)
        }
        return value
    }

    private static func bitLength(_ limbs: [UInt64]) -> Int {
        let normalized = normalizedLimbs(limbs)
        guard let top = normalized.last, top != 0 else { return 0 }
        return (normalized.count - 1) * 32 + (64 - top.leadingZeroBitCount)
    }

    private static func maskedLimbs(_ limbs: [UInt64], bitCount: Int) -> [UInt64] {
        var result = limbs
        let fullLimbs = bitCount / 32
        let remainingBits = bitCount % 32
        if result.count > fullLimbs + (remainingBits == 0 ? 0 : 1) {
            result = Array(result.prefix(fullLimbs + (remainingBits == 0 ? 0 : 1)))
        }
        if remainingBits != 0, result.indices.contains(fullLimbs) {
            result[fullLimbs] &= (UInt64(1) << UInt64(remainingBits)) - 1
        }
        return normalizedLimbs(result)
    }

    private static func shiftedRightLimbs(_ limbs: [UInt64], bitCount: Int) -> [UInt64] {
        let limbShift = bitCount / 32
        let bitShift = bitCount % 32
        guard limbShift < limbs.count else { return [0] }
        var result: [UInt64] = []
        for index in limbShift..<limbs.count {
            var value = limbs[index] >> UInt64(bitShift)
            if bitShift != 0, index + 1 < limbs.count {
                value |= limbs[index + 1] << UInt64(32 - bitShift)
            }
            result.append(value & 0xffff_ffff)
        }
        return normalizedLimbs(result)
    }

    private static func compareLimbs(_ lhs: [UInt64], _ rhs: [UInt64]) -> Int {
        let left = normalizedLimbs(lhs)
        let right = normalizedLimbs(rhs)
        if left.count != right.count { return left.count > right.count ? 1 : -1 }
        for index in stride(from: left.count - 1, through: 0, by: -1) {
            if left[index] != right[index] {
                return left[index] > right[index] ? 1 : -1
            }
        }
        return 0
    }

    private static func subtractLimbs(_ lhs: [UInt64], _ rhs: [UInt64]) -> [UInt64] {
        var result = [UInt64](repeating: 0, count: lhs.count)
        var borrow: Int64 = 0
        for index in lhs.indices {
            let subtrahend = rhs.indices.contains(index) ? Int64(rhs[index]) : 0
            var value = Int64(lhs[index]) - subtrahend - borrow
            if value < 0 {
                value += Int64(1) << 32
                borrow = 1
            } else {
                borrow = 0
            }
            result[index] = UInt64(value)
        }
        return normalizedLimbs(result)
    }

    struct SGHMACSHA256Context {
        private let innerHash: [UInt32]
        private let outerHash: [UInt32]
        private let storedKey: Data

        init(key: Data) {
            #if canImport(CryptoKit)
            // CryptoKit path does not need precomputed pads; keep values unused.
            innerHash = []
            outerHash = []
            storedKey = key
            #else
            var keyBytes = [UInt8](key)
            if keyBytes.count > 64 {
                keyBytes = [UInt8](SGBackupCrypto.sha256(Data(keyBytes)))
            }
            if keyBytes.count < 64 {
                keyBytes += Array(repeating: 0, count: 64 - keyBytes.count)
            }
            innerHash = SGBackupCrypto.sha256State(afterBlock: Data(keyBytes.map { $0 ^ 0x36 }))
            outerHash = SGBackupCrypto.sha256State(afterBlock: Data(keyBytes.map { $0 ^ 0x5c }))
            storedKey = key
            #endif
        }

        func authenticate(_ message: Data) -> Data {
            #if canImport(CryptoKit)
            let mac = HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: storedKey))
            return Data(mac)
            #else
            let inner = SGBackupCrypto.sha256(message, initialHash: innerHash, processedByteCount: 64)
            return SGBackupCrypto.sha256(inner, initialHash: outerHash, processedByteCount: 64)
            #endif
        }
    }
}
