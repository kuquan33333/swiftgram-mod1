import Foundation

/// Crypto giao thức Zalo Web, thuần Swift (không phụ thuộc CryptoKit/
/// CommonCrypto nên test được trên Linux và không thêm dep Bazel).
/// Thuật toán theo bằng chứng zca-js 2.4.0 `dist/utils.js`
/// (docs/swiftgram-muse/12-zalo-web-transport.md):
/// - params/response: AES-CBC, IV 16 byte 0, PKCS7.
/// - ParamsEncryptor: zcid AES-CBC khoá UTF-8 cố định, hex hoa;
///   encryptKey ghép even/odd từ MD5(zcid_ext) và zcid.
/// - signkey/imei: MD5.
/// - sự kiện WS encrypt 2/3: AES-GCM (iv 16 byte đầu, AAD 16 byte tiếp,
///   tag 16 byte cuối) rồi inflate zlib trừ encrypt 3; encrypt 1 chỉ inflate.
public enum SGZaloCryptoError: Error, Equatable, Sendable {
    case invalidKeyLength
    case invalidBase64
    case invalidCiphertextLength
    case invalidPadding
    case authenticationFailed
    case missingCipherKey
    case invalidEncryptType(Int)
    case decompressionFailed
    case outputTooLarge
}

// MARK: - MD5 (RFC 1321)

public enum SGZaloMD5 {
    public static func hash(_ data: Data) -> Data {
        let s: [UInt32] = [
            7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22,
            5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20,
            4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
            6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21,
        ]
        let k: [UInt32] = (0..<64).map {
            UInt32(floor(abs(sin(Double($0 + 1))) * 4294967296.0))
        }
        var message = [UInt8](data)
        let bitLength = UInt64(message.count) * 8
        message.append(0x80)
        while message.count % 64 != 56 { message.append(0) }
        for i in 0..<8 { message.append(UInt8((bitLength >> (8 * i)) & 0xFF)) }

        var a0: UInt32 = 0x67452301
        var b0: UInt32 = 0xEFCDAB89
        var c0: UInt32 = 0x98BADCFE
        var d0: UInt32 = 0x10325476
        for chunkStart in stride(from: 0, to: message.count, by: 64) {
            var m = [UInt32](repeating: 0, count: 16)
            for i in 0..<16 {
                let j = chunkStart + i * 4
                m[i] = UInt32(message[j]) | UInt32(message[j + 1]) << 8
                    | UInt32(message[j + 2]) << 16 | UInt32(message[j + 3]) << 24
            }
            var a = a0, b = b0, c = c0, d = d0
            for i in 0..<64 {
                let f: UInt32
                let g: Int
                switch i / 16 {
                case 0: f = (b & c) | (~b & d); g = i
                case 1: f = (d & b) | (~d & c); g = (5 * i + 1) % 16
                case 2: f = b ^ c ^ d; g = (3 * i + 5) % 16
                default: f = c ^ (b | ~d); g = (7 * i) % 16
                }
                let sum = a &+ f &+ k[i] &+ m[g]
                a = d; d = c; c = b
                b = b &+ ((sum << s[i]) | (sum >> (32 - s[i])))
            }
            a0 &+= a; b0 &+= b; c0 &+= c; d0 &+= d
        }
        var out = Data(capacity: 16)
        for value in [a0, b0, c0, d0] {
            for i in 0..<4 { out.append(UInt8((value >> (8 * i)) & 0xFF)) }
        }
        return out
    }

    public static func hex(_ string: String) -> String {
        hash(Data(string.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - AES block cipher (FIPS-197), khoá 128/192/256

enum SGZaloAES {
    private static func gfMultiply(_ a: UInt8, _ b: UInt8) -> UInt8 {
        var result: UInt8 = 0
        var x = a
        var y = b
        while y != 0 {
            if y & 1 != 0 { result ^= x }
            x = (x & 0x80 != 0) ? (x << 1) ^ 0x1B : x << 1
            y >>= 1
        }
        return result
    }

    private static func gfInverse(_ a: UInt8) -> UInt8 {
        if a == 0 { return 0 }
        var result: UInt8 = 1
        var base = a
        var exponent = 254
        while exponent > 0 {
            if exponent & 1 != 0 { result = gfMultiply(result, base) }
            base = gfMultiply(base, base)
            exponent >>= 1
        }
        return result
    }

    private static let sBox: [UInt8] = (0..<256).map { value in
        let inv = gfInverse(UInt8(value))
        var s = inv
        for shift in 1...4 {
            s ^= (inv << shift) | (inv >> (8 - shift))
        }
        return s ^ 0x63
    }

    private static let invSBox: [UInt8] = {
        var table = [UInt8](repeating: 0, count: 256)
        for (index, value) in sBox.enumerated() { table[Int(value)] = UInt8(index) }
        return table
    }()

    struct KeySchedule {
        let roundKeys: [[UInt8]]
        var rounds: Int { roundKeys.count - 1 }
    }

    static func expandKey(_ key: [UInt8]) throws -> KeySchedule {
        guard [16, 24, 32].contains(key.count) else {
            throw SGZaloCryptoError.invalidKeyLength
        }
        let nk = key.count / 4
        let nr = nk + 6
        var words: [[UInt8]] = (0..<nk).map { Array(key[$0 * 4..<$0 * 4 + 4]) }
        var rcon: UInt8 = 1
        for i in nk..<(4 * (nr + 1)) {
            var temp = words[i - 1]
            if i % nk == 0 {
                temp = [sBox[Int(temp[1])] ^ rcon, sBox[Int(temp[2])],
                        sBox[Int(temp[3])], sBox[Int(temp[0])]]
                rcon = gfMultiply(rcon, 2)
            } else if nk > 6 && i % nk == 4 {
                temp = temp.map { sBox[Int($0)] }
            }
            words.append((0..<4).map { words[i - nk][$0] ^ temp[$0] })
        }
        let roundKeys = (0...nr).map { round in
            (0..<4).flatMap { words[round * 4 + $0] }
        }
        return KeySchedule(roundKeys: roundKeys)
    }

    private static func addRoundKey(_ state: inout [UInt8], _ roundKey: [UInt8]) {
        for i in 0..<16 { state[i] ^= roundKey[i] }
    }

    private static func shiftRows(_ state: inout [UInt8]) {
        let old = state
        for row in 0..<4 {
            for col in 0..<4 {
                state[col * 4 + row] = old[((col + row) % 4) * 4 + row]
            }
        }
    }

    private static func invShiftRows(_ state: inout [UInt8]) {
        let old = state
        for row in 0..<4 {
            for col in 0..<4 {
                state[col * 4 + row] = old[((col + 4 - row) % 4) * 4 + row]
            }
        }
    }

    private static func mixColumns(_ state: inout [UInt8]) {
        for col in 0..<4 {
            let i = col * 4
            let a = Array(state[i..<i + 4])
            state[i] = gfMultiply(a[0], 2) ^ gfMultiply(a[1], 3) ^ a[2] ^ a[3]
            state[i + 1] = a[0] ^ gfMultiply(a[1], 2) ^ gfMultiply(a[2], 3) ^ a[3]
            state[i + 2] = a[0] ^ a[1] ^ gfMultiply(a[2], 2) ^ gfMultiply(a[3], 3)
            state[i + 3] = gfMultiply(a[0], 3) ^ a[1] ^ a[2] ^ gfMultiply(a[3], 2)
        }
    }

    private static func invMixColumns(_ state: inout [UInt8]) {
        for col in 0..<4 {
            let i = col * 4
            let a = Array(state[i..<i + 4])
            state[i] = gfMultiply(a[0], 14) ^ gfMultiply(a[1], 11)
                ^ gfMultiply(a[2], 13) ^ gfMultiply(a[3], 9)
            state[i + 1] = gfMultiply(a[0], 9) ^ gfMultiply(a[1], 14)
                ^ gfMultiply(a[2], 11) ^ gfMultiply(a[3], 13)
            state[i + 2] = gfMultiply(a[0], 13) ^ gfMultiply(a[1], 9)
                ^ gfMultiply(a[2], 14) ^ gfMultiply(a[3], 11)
            state[i + 3] = gfMultiply(a[0], 11) ^ gfMultiply(a[1], 13)
                ^ gfMultiply(a[2], 9) ^ gfMultiply(a[3], 14)
        }
    }

    static func encryptBlock(_ block: [UInt8], schedule: KeySchedule) -> [UInt8] {
        var state = block
        addRoundKey(&state, schedule.roundKeys[0])
        for round in 1..<schedule.rounds {
            state = state.map { sBox[Int($0)] }
            shiftRows(&state)
            mixColumns(&state)
            addRoundKey(&state, schedule.roundKeys[round])
        }
        state = state.map { sBox[Int($0)] }
        shiftRows(&state)
        addRoundKey(&state, schedule.roundKeys[schedule.rounds])
        return state
    }

    static func decryptBlock(_ block: [UInt8], schedule: KeySchedule) -> [UInt8] {
        var state = block
        addRoundKey(&state, schedule.roundKeys[schedule.rounds])
        for round in stride(from: schedule.rounds - 1, through: 1, by: -1) {
            invShiftRows(&state)
            state = state.map { invSBox[Int($0)] }
            addRoundKey(&state, schedule.roundKeys[round])
            invMixColumns(&state)
        }
        invShiftRows(&state)
        state = state.map { invSBox[Int($0)] }
        addRoundKey(&state, schedule.roundKeys[0])
        return state
    }

    /// AES-CBC IV 0 + PKCS7 (zca-js encodeAES / ParamsEncryptor.encodeAES).
    static func cbcEncrypt(_ plaintext: Data, key: Data) throws -> Data {
        let schedule = try expandKey([UInt8](key))
        var padded = [UInt8](plaintext)
        let pad = 16 - (padded.count % 16)
        padded += [UInt8](repeating: UInt8(pad), count: pad)
        var previous = [UInt8](repeating: 0, count: 16)
        var out = Data(capacity: padded.count)
        for start in stride(from: 0, to: padded.count, by: 16) {
            let block = (0..<16).map { padded[start + $0] ^ previous[$0] }
            previous = encryptBlock(block, schedule: schedule)
            out.append(contentsOf: previous)
        }
        return out
    }

    static func cbcDecrypt(_ ciphertext: Data, key: Data) throws -> Data {
        guard !ciphertext.isEmpty, ciphertext.count % 16 == 0 else {
            throw SGZaloCryptoError.invalidCiphertextLength
        }
        let schedule = try expandKey([UInt8](key))
        let bytes = [UInt8](ciphertext)
        var previous = [UInt8](repeating: 0, count: 16)
        var plain = [UInt8]()
        plain.reserveCapacity(bytes.count)
        for start in stride(from: 0, to: bytes.count, by: 16) {
            let block = Array(bytes[start..<start + 16])
            let decrypted = decryptBlock(block, schedule: schedule)
            plain += (0..<16).map { decrypted[$0] ^ previous[$0] }
            previous = block
        }
        guard let pad = plain.last, pad >= 1, pad <= 16, Int(pad) <= plain.count,
              plain.suffix(Int(pad)).allSatisfy({ $0 == pad }) else {
            throw SGZaloCryptoError.invalidPadding
        }
        return Data(plain.dropLast(Int(pad)))
    }
}

// MARK: - AES-GCM giải mã (NIST SP 800-38D), iv 16 byte như Zalo

enum SGZaloGCM {
    private static func gf128Multiply(_ x: [UInt8], _ y: [UInt8]) -> [UInt8] {
        var z = [UInt8](repeating: 0, count: 16)
        var v = y
        for i in 0..<128 {
            if (x[i / 8] >> (7 - i % 8)) & 1 != 0 {
                for j in 0..<16 { z[j] ^= v[j] }
            }
            let lsb = v[15] & 1
            for j in stride(from: 15, through: 1, by: -1) {
                v[j] = (v[j] >> 1) | (v[j - 1] << 7)
            }
            v[0] >>= 1
            if lsb != 0 { v[0] ^= 0xE1 }
        }
        return z
    }

    private static func ghash(h: [UInt8], aad: [UInt8], ciphertext: [UInt8]) -> [UInt8] {
        var y = [UInt8](repeating: 0, count: 16)
        func absorb(_ data: [UInt8]) {
            for start in stride(from: 0, to: data.count, by: 16) {
                var block = Array(data[start..<min(start + 16, data.count)])
                block += [UInt8](repeating: 0, count: 16 - block.count)
                for j in 0..<16 { y[j] ^= block[j] }
                y = gf128Multiply(y, h)
            }
        }
        absorb(aad)
        absorb(ciphertext)
        var lengthBlock = [UInt8](repeating: 0, count: 16)
        let aadBits = UInt64(aad.count) * 8
        let cipherBits = UInt64(ciphertext.count) * 8
        for i in 0..<8 {
            lengthBlock[7 - i] = UInt8((aadBits >> (8 * i)) & 0xFF)
            lengthBlock[15 - i] = UInt8((cipherBits >> (8 * i)) & 0xFF)
        }
        for j in 0..<16 { y[j] ^= lengthBlock[j] }
        return gf128Multiply(y, h)
    }

    /// Giải mã + xác thực tag. `iv`/`aad` 16 byte theo decodeEventData.
    static func decrypt(
        ciphertextAndTag: Data, key: Data, iv: Data, aad: Data
    ) throws -> Data {
        guard ciphertextAndTag.count >= 16 else {
            throw SGZaloCryptoError.invalidCiphertextLength
        }
        let schedule = try SGZaloAES.expandKey([UInt8](key))
        let h = SGZaloAES.encryptBlock([UInt8](repeating: 0, count: 16), schedule: schedule)
        let ivBytes = [UInt8](iv)
        let j0: [UInt8]
        if ivBytes.count == 12 {
            j0 = ivBytes + [0, 0, 0, 1]
        } else {
            // J0 = GHASH_H(IV || 0^s || [len(IV)]_64)
            var y = [UInt8](repeating: 0, count: 16)
            for start in stride(from: 0, to: ivBytes.count, by: 16) {
                var block = Array(ivBytes[start..<min(start + 16, ivBytes.count)])
                block += [UInt8](repeating: 0, count: 16 - block.count)
                for j in 0..<16 { y[j] ^= block[j] }
                y = gf128Multiply(y, h)
            }
            var lengthBlock = [UInt8](repeating: 0, count: 16)
            let ivBits = UInt64(ivBytes.count) * 8
            for i in 0..<8 { lengthBlock[15 - i] = UInt8((ivBits >> (8 * i)) & 0xFF) }
            for j in 0..<16 { y[j] ^= lengthBlock[j] }
            j0 = gf128Multiply(y, h)
        }
        let all = [UInt8](ciphertextAndTag)
        let ciphertext = Array(all.dropLast(16))
        let tag = Array(all.suffix(16))
        let s = ghash(h: h, aad: [UInt8](aad), ciphertext: ciphertext)
        let masked = SGZaloAES.encryptBlock(j0, schedule: schedule)
        let expectedTag = (0..<16).map { s[$0] ^ masked[$0] }
        var diff: UInt8 = 0
        for i in 0..<16 { diff |= expectedTag[i] ^ tag[i] }
        guard diff == 0 else { throw SGZaloCryptoError.authenticationFailed }

        var counter = j0
        func incrementCounter() {
            var value = UInt32(counter[12]) << 24 | UInt32(counter[13]) << 16
                | UInt32(counter[14]) << 8 | UInt32(counter[15])
            value &+= 1
            counter[12] = UInt8((value >> 24) & 0xFF)
            counter[13] = UInt8((value >> 16) & 0xFF)
            counter[14] = UInt8((value >> 8) & 0xFF)
            counter[15] = UInt8(value & 0xFF)
        }
        var plain = Data(capacity: ciphertext.count)
        for start in stride(from: 0, to: ciphertext.count, by: 16) {
            incrementCounter()
            let keystream = SGZaloAES.encryptBlock(counter, schedule: schedule)
            let chunk = ciphertext[start..<min(start + 16, ciphertext.count)]
            plain.append(contentsOf: chunk.enumerated().map { $0.element ^ keystream[$0.offset] })
        }
        return plain
    }
}

// MARK: - Inflate zlib/DEFLATE (RFC 1950/1951), trần đầu ra chống zip-bomb

enum SGZaloInflate {
    static let maxOutput = 16 * 1024 * 1024

    private struct BitReader {
        let bytes: [UInt8]
        var position = 0
        var bitBuffer: UInt32 = 0
        var bitCount = 0

        mutating func bits(_ count: Int) throws -> Int {
            while bitCount < count {
                guard position < bytes.count else {
                    throw SGZaloCryptoError.decompressionFailed
                }
                bitBuffer |= UInt32(bytes[position]) << bitCount
                position += 1
                bitCount += 8
            }
            let value = Int(bitBuffer & ((1 << count) - 1))
            bitBuffer >>= count
            bitCount -= count
            return value
        }

        mutating func alignToByte() {
            let drop = bitCount % 8
            bitBuffer >>= drop
            bitCount -= drop
        }
    }

    private struct Huffman {
        /// (code, length) -> symbol; code đọc từng bit MSB-first.
        let table: [Int: Int]
        let maxLength: Int

        init(lengths: [Int]) throws {
            var counts = [Int: Int]()
            for length in lengths where length > 0 { counts[length, default: 0] += 1 }
            guard let maxLength = counts.keys.max(), maxLength <= 15 else {
                throw SGZaloCryptoError.decompressionFailed
            }
            var nextCode = [Int: Int]()
            var code = 0
            for length in 1...maxLength {
                code = (code + (counts[length - 1] ?? 0)) << 1
                nextCode[length] = code
            }
            var table = [Int: Int]()
            for (symbol, length) in lengths.enumerated() where length > 0 {
                let symbolCode = nextCode[length] ?? 0
                table[(length << 16) | symbolCode] = symbol
                nextCode[length] = symbolCode + 1
            }
            self.table = table
            self.maxLength = maxLength
        }

        func decode(_ reader: inout BitReader) throws -> Int {
            var code = 0
            for length in 1...maxLength {
                code = (code << 1) | (try reader.bits(1))
                if let symbol = table[(length << 16) | code] { return symbol }
            }
            throw SGZaloCryptoError.decompressionFailed
        }
    }

    static func inflate(_ data: Data) throws -> Data {
        var bytes = [UInt8](data)
        // Header zlib 2 byte: CMF/FLG, CM=8, kiểm tra FCHECK.
        if bytes.count >= 2, bytes[0] & 0x0F == 8,
           (Int(bytes[0]) << 8 | Int(bytes[1])) % 31 == 0 {
            guard bytes[1] & 0x20 == 0 else { // FDICT không hỗ trợ
                throw SGZaloCryptoError.decompressionFailed
            }
            bytes = Array(bytes.dropFirst(2))
        }
        var reader = BitReader(bytes: bytes)
        var output = [UInt8]()
        while true {
            let isFinal = try reader.bits(1) == 1
            let blockType = try reader.bits(2)
            switch blockType {
            case 0:
                reader.alignToByte()
                // Sau align, phần còn trong bitBuffer là byte nguyên tiếp theo.
                var header = [UInt8]()
                while header.count < 4 {
                    header.append(UInt8(try reader.bits(8)))
                }
                let length = Int(header[0]) | Int(header[1]) << 8
                let complement = Int(header[2]) | Int(header[3]) << 8
                guard length == (~complement & 0xFFFF) else {
                    throw SGZaloCryptoError.decompressionFailed
                }
                for _ in 0..<length {
                    output.append(UInt8(try reader.bits(8)))
                    if output.count > maxOutput { throw SGZaloCryptoError.outputTooLarge }
                }
            case 1, 2:
                let literalLengths: [Int]
                let distanceLengths: [Int]
                if blockType == 1 {
                    literalLengths = (0..<288).map {
                        switch $0 {
                        case 0...143: return 8
                        case 144...255: return 9
                        case 256...279: return 7
                        default: return 8
                        }
                    }
                    distanceLengths = [Int](repeating: 5, count: 30)
                } else {
                    let hlit = try reader.bits(5) + 257
                    let hdist = try reader.bits(5) + 1
                    let hclen = try reader.bits(4) + 4
                    let order = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]
                    var codeLengths = [Int](repeating: 0, count: 19)
                    for i in 0..<hclen { codeLengths[order[i]] = try reader.bits(3) }
                    let codeHuffman = try Huffman(lengths: codeLengths)
                    var lengths = [Int]()
                    while lengths.count < hlit + hdist {
                        let symbol = try codeHuffman.decode(&reader)
                        switch symbol {
                        case 0...15:
                            lengths.append(symbol)
                        case 16:
                            guard let previous = lengths.last else {
                                throw SGZaloCryptoError.decompressionFailed
                            }
                            lengths += [Int](repeating: previous, count: try reader.bits(2) + 3)
                        case 17:
                            lengths += [Int](repeating: 0, count: try reader.bits(3) + 3)
                        case 18:
                            lengths += [Int](repeating: 0, count: try reader.bits(7) + 11)
                        default:
                            throw SGZaloCryptoError.decompressionFailed
                        }
                    }
                    guard lengths.count == hlit + hdist else {
                        throw SGZaloCryptoError.decompressionFailed
                    }
                    literalLengths = Array(lengths[..<hlit])
                    distanceLengths = Array(lengths[hlit...])
                }
                let literalHuffman = try Huffman(lengths: literalLengths)
                let distanceHuffman = try Huffman(lengths: distanceLengths)
                let lengthBase = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31,
                                  35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
                let lengthExtra = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2,
                                   3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
                let distanceBase = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193,
                                    257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145,
                                    8193, 12289, 16385, 24577]
                let distanceExtra = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6,
                                     7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]
                while true {
                    let symbol = try literalHuffman.decode(&reader)
                    if symbol < 256 {
                        output.append(UInt8(symbol))
                        if output.count > maxOutput { throw SGZaloCryptoError.outputTooLarge }
                    } else if symbol == 256 {
                        break
                    } else {
                        let lengthIndex = symbol - 257
                        guard lengthIndex < lengthBase.count else {
                            throw SGZaloCryptoError.decompressionFailed
                        }
                        var length = lengthBase[lengthIndex]
                        if lengthExtra[lengthIndex] > 0 {
                            length += try reader.bits(lengthExtra[lengthIndex])
                        }
                        let distanceSymbol = try distanceHuffman.decode(&reader)
                        guard distanceSymbol < distanceBase.count else {
                            throw SGZaloCryptoError.decompressionFailed
                        }
                        var distance = distanceBase[distanceSymbol]
                        if distanceExtra[distanceSymbol] > 0 {
                            distance += try reader.bits(distanceExtra[distanceSymbol])
                        }
                        guard distance <= output.count else {
                            throw SGZaloCryptoError.decompressionFailed
                        }
                        var source = output.count - distance
                        for _ in 0..<length {
                            output.append(output[source])
                            source += 1
                            if output.count > maxOutput { throw SGZaloCryptoError.outputTooLarge }
                        }
                    }
                }
            default:
                throw SGZaloCryptoError.decompressionFailed
            }
            if isFinal { break }
        }
        return Data(output)
    }
}

// MARK: - ParamsEncryptor + signkey + imei (utils.js)

/// Mã hoá params bước getLoginInfo. Khoá cố định zcid là hằng giao thức
/// quan sát từ zca-js; rà soát giấy phép/điều khoản trước thương mại.
public struct SGZaloParamsEncryptor: Sendable, Equatable {
    public let zcid: String
    public let zcidExt: String
    public let encryptKey: String
    public let encVer = "v2"

    private static let zcidKey = "3FC4F0D2AB50057BCE0D90D9187A22B1"

    public init(type: Int, imei: String, firstLaunchTime: Int64, zcidExt: String? = nil) throws {
        let message = "\(type),\(imei),\(firstLaunchTime)"
        let cipher = try SGZaloAES.cbcEncrypt(
            Data(message.utf8), key: Data(Self.zcidKey.utf8))
        self.zcid = cipher.map { String(format: "%02X", $0) }.joined()
        self.zcidExt = zcidExt ?? Self.randomHexString()
        self.encryptKey = try Self.deriveEncryptKey(zcid: zcid, zcidExt: self.zcidExt)
    }

    /// encryptKey = even(MD5(zcid_ext) hoa)[0..<8] + even(zcid)[0..<12]
    /// + reverse(odd(zcid))[0..<12] — đúng 32 ký tự, dùng làm khoá UTF-8.
    static func deriveEncryptKey(zcid: String, zcidExt: String) throws -> String {
        let md5Upper = SGZaloMD5.hex(zcidExt).uppercased()
        func evenChars(_ string: String) -> [Character] {
            string.enumerated().filter { $0.offset % 2 == 0 }.map(\.element)
        }
        func oddChars(_ string: String) -> [Character] {
            string.enumerated().filter { $0.offset % 2 == 1 }.map(\.element)
        }
        let part1 = evenChars(md5Upper).prefix(8)
        let part2 = evenChars(zcid).prefix(12)
        let part3 = oddChars(zcid).reversed().prefix(12)
        guard part1.count == 8, part2.count == 12, part3.count == 12 else {
            throw SGZaloCryptoError.invalidCiphertextLength
        }
        return String(part1 + part2 + part3)
    }

    private static func randomHexString() -> String {
        let length = Int.random(in: 6...12)
        let hex = Array("0123456789abcdef")
        return String((0..<length).map { _ in hex.randomElement() ?? "0" })
    }

    /// Params gửi kèm getLoginInfo (chưa gồm signkey/zpw_*).
    public func getParams() -> [String: String] {
        ["zcid": zcid, "zcid_ext": zcidExt, "enc_ver": encVer]
    }

    /// Mã hoá JSON dữ liệu bằng encryptKey (UTF-8) -> base64.
    public func encryptData(_ json: Data) throws -> String {
        try SGZaloAES.cbcEncrypt(json, key: Data(encryptKey.utf8))
            .base64EncodedString()
    }

    /// Giải mã `data` response getLoginInfo bằng encryptKey.
    public func decryptData(_ base64: String) throws -> Data {
        guard let cipher = Data(base64Encoded: base64) else {
            throw SGZaloCryptoError.invalidBase64
        }
        return try SGZaloAES.cbcDecrypt(cipher, key: Data(encryptKey.utf8))
    }
}

public enum SGZaloSignKey {
    /// MD5("zsecure" + type + giá trị params theo thứ tự khoá đã sắp xếp).
    public static func sign(type: String, params: [String: String]) -> String {
        var material = "zsecure" + type
        for key in params.keys.sorted() {
            material += params[key] ?? ""
        }
        return SGZaloMD5.hex(material)
    }

    /// imei web: UUID + "-" + MD5(userAgent), cố định theo nick.
    public static func imei(userAgent: String, uuid: UUID = UUID()) -> String {
        "\(uuid.uuidString.lowercased())-\(SGZaloMD5.hex(userAgent))"
    }
}

// MARK: - SGZaloCrypto bản thật

/// Crypto thật cho transport: params/response AES-CBC secretKey base64,
/// sự kiện WS encrypt 0–3. Thuần Swift, dùng được cả iOS lẫn Linux test.
public struct SGZaloWebCrypto: SGZaloCrypto {
    public init() {}

    public func encryptParams(_ json: Data, secretKeyBase64: String) throws -> String {
        guard let key = Data(base64Encoded: secretKeyBase64) else {
            throw SGZaloCryptoError.invalidBase64
        }
        return try SGZaloAES.cbcEncrypt(json, key: key).base64EncodedString()
    }

    public func decryptResponse(_ base64: String, secretKeyBase64: String) throws -> Data {
        guard let key = Data(base64Encoded: secretKeyBase64) else {
            throw SGZaloCryptoError.invalidBase64
        }
        // zca-js decodeURIComponent trước khi parse base64.
        let decoded = base64.removingPercentEncoding ?? base64
        guard let cipher = Data(base64Encoded: decoded) else {
            throw SGZaloCryptoError.invalidBase64
        }
        return try SGZaloAES.cbcDecrypt(cipher, key: key)
    }

    /// Trả JSON thô của sự kiện. encrypt 0: data là JSON; 1: base64+inflate;
    /// 2: base64(URL-encoded) AES-GCM rồi inflate; 3: AES-GCM không inflate.
    public func decryptEvent(
        data: String, encryptType: Int, cipherKeyBase64: String?
    ) throws -> Data {
        guard (0...3).contains(encryptType) else {
            throw SGZaloCryptoError.invalidEncryptType(encryptType)
        }
        if encryptType == 0 { return Data(data.utf8) }
        let encoded = encryptType == 1 ? data : (data.removingPercentEncoding ?? data)
        guard let blob = Data(base64Encoded: encoded) else {
            throw SGZaloCryptoError.invalidBase64
        }
        if encryptType == 1 {
            return try SGZaloInflate.inflate(blob)
        }
        guard let cipherKeyBase64, let key = Data(base64Encoded: cipherKeyBase64) else {
            throw SGZaloCryptoError.missingCipherKey
        }
        guard blob.count >= 48 else {
            throw SGZaloCryptoError.invalidCiphertextLength
        }
        let plain = try SGZaloGCM.decrypt(
            ciphertextAndTag: blob.dropFirst(32),
            key: key,
            iv: blob.prefix(16),
            aad: blob.dropFirst(16).prefix(16))
        return encryptType == 3 ? plain : try SGZaloInflate.inflate(plain)
    }
}
