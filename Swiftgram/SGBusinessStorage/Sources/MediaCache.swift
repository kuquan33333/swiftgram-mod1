import Foundation
import SGBusinessCore

/// Cache tệp avatar/media của Business Suite với trần dung lượng cứng
/// (100–200MB theo SGPrivacySettings).
///
/// - Tên tệp là SHA-256 của khoá logic (URL avatar/id media): khoá dài
///   hay chứa ký tự lạ đều an toàn, không lộ URL/tên khách trong tên tệp.
/// - Tuổi LRU lấy từ thời gian sửa tệp; đọc trúng thì chạm lại mtime.
/// - Mọi lượt ghi xong đều dọn LRU về dưới trần (SGMediaCachePolicy),
///   tệp đơn lẻ vượt trần bị từ chối ngay, không phá trần.
/// - Thư mục cache: hệ thống được phép xoá khi thiếu dung lượng, và
///   xoá toàn bộ dữ liệu Business gọi clearAll() xoá sạch tại chỗ.
/// Logic thuần Foundation nên test được trên Linux.
public final class SGMediaCacheStore: @unchecked Sendable {
    public let directory: URL
    private let lock = NSLock()
    private var _limitBytes: Int64

    public var limitBytes: Int64 {
        lock.lock(); defer { lock.unlock() }
        return _limitBytes
    }

    public init(directory: URL, limitBytes: Int64) {
        self.directory = directory
        self._limitBytes = max(0, limitBytes)
        try? FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
    }

    /// Đổi trần (người dùng chọn 100/150/200MB) và dọn ngay về trần mới.
    @discardableResult
    public func setLimitBytes(_ newLimit: Int64) -> SGMediaCacheUsage {
        lock.lock(); defer { lock.unlock() }
        _limitBytes = max(0, newLimit)
        enforceLimitLocked(protecting: nil)
        return usageLocked()
    }

    /// Ghi một tệp vào cache. Trả false khi tệp rỗng/vượt trần/ghi lỗi —
    /// người gọi cứ hiển thị từ mạng/bộ nhớ, không giả vờ đã cache.
    @discardableResult
    public func store(_ data: Data, key: String, kind: SGMediaCacheKind) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard SGMediaCachePolicy.canStore(
            sizeBytes: Int64(data.count), limitBytes: _limitBytes) else {
            return false
        }
        try? FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
        let file = fileURL(key: key, kind: kind)
        do {
            try data.write(to: file, options: [.atomic])
        } catch {
            return false
        }
        applyFileProtection(file)
        enforceLimitLocked(protecting: entryKey(kind: kind, key: key))
        return FileManager.default.fileExists(atPath: file.path)
    }

    /// Đọc tệp đã cache; trúng thì cập nhật tuổi LRU. Không có -> nil.
    public func data(key: String, kind: SGMediaCacheKind) -> Data? {
        lock.lock(); defer { lock.unlock() }
        let file = fileURL(key: key, kind: kind)
        guard let data = try? Data(contentsOf: file), !data.isEmpty else {
            return nil
        }
        try? FileManager.default.setAttributes(
            [.modificationDate: Date()], ofItemAtPath: file.path)
        return data
    }

    public func remove(key: String, kind: SGMediaCacheKind) {
        lock.lock(); defer { lock.unlock() }
        try? FileManager.default.removeItem(at: fileURL(key: key, kind: kind))
    }

    /// Xoá sạch cache (nút dọn cache + xoá toàn bộ dữ liệu Business).
    public func clearAll() {
        lock.lock(); defer { lock.unlock() }
        for entry in entriesLocked() {
            try? FileManager.default.removeItem(
                at: directory.appendingPathComponent(entry.key))
        }
    }

    public func usage() -> SGMediaCacheUsage {
        lock.lock(); defer { lock.unlock() }
        return usageLocked()
    }

    /// Dọn LRU về dưới trần hiện tại (khởi động app, sau khi đổi trần).
    @discardableResult
    public func enforceLimit() -> SGMediaCacheUsage {
        lock.lock(); defer { lock.unlock() }
        enforceLimitLocked(protecting: nil)
        return usageLocked()
    }

    // MARK: - Nội bộ (đã giữ lock)

    /// Khoá entry nội bộ = tên tệp, để evictionKeys trả đúng tệp cần xoá.
    private func entryKey(kind: SGMediaCacheKind, key: String) -> String {
        "\(kind.rawValue)-\(SGMediaCacheHash.sha256Hex(key)).bin"
    }

    private func fileURL(key: String, kind: SGMediaCacheKind) -> URL {
        directory.appendingPathComponent(entryKey(kind: kind, key: key))
    }

    private func entriesLocked() -> [SGMediaCacheEntry] {
        let names = (try? FileManager.default.contentsOfDirectory(
            atPath: directory.path)) ?? []
        return names.compactMap { name in
            guard name.hasSuffix(".bin") else { return nil }
            let kind: SGMediaCacheKind = name.hasPrefix("avatar-") ? .avatar : .media
            let path = directory.appendingPathComponent(name).path
            let attributes = try? FileManager.default.attributesOfItem(atPath: path)
            let size = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
            let modified = attributes?[.modificationDate] as? Date ?? Date(timeIntervalSince1970: 0)
            return SGMediaCacheEntry(
                key: name, kind: kind, sizeBytes: size, lastAccessAt: modified)
        }
    }

    private func usageLocked() -> SGMediaCacheUsage {
        let entries = entriesLocked()
        return SGMediaCacheUsage(
            totalBytes: entries.reduce(Int64(0)) { $0 + max(0, $1.sizeBytes) },
            fileCount: entries.count)
    }

    private func enforceLimitLocked(protecting protectedKey: String?) {
        let entries = entriesLocked()
        let evict = SGMediaCachePolicy.evictionKeys(
            entries: entries, limitBytes: _limitBytes, protecting: protectedKey)
        for name in evict {
            try? FileManager.default.removeItem(
                at: directory.appendingPathComponent(name))
        }
    }

    private func applyFileProtection(_ file: URL) {
        #if canImport(Darwin)
        // Avatar/media khách: mã hoá tới lần mở khoá đầu tiên như DB.
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: file.path)
        #endif
    }
}

/// SHA-256 thuần Swift cho tên tệp cache. Không dùng CryptoKit/
/// CommonCrypto để cùng một mã chạy và test được trên Linux; đây chỉ
/// là băm đặt tên tệp, không phải cơ chế bảo mật.
enum SGMediaCacheHash {
    static func sha256Hex(_ text: String) -> String {
        sha256(Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func sha256(_ data: Data) -> [UInt8] {
        let k: [UInt32] = [
            0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5,
            0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
            0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3,
            0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
            0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc,
            0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
            0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7,
            0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
            0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13,
            0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
            0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3,
            0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
            0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5,
            0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
            0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208,
            0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
        ]
        var h: [UInt32] = [
            0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
            0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
        ]

        var message = [UInt8](data)
        let bitLength = UInt64(message.count) * 8
        message.append(0x80)
        while message.count % 64 != 56 { message.append(0) }
        for shift in stride(from: 56, through: 0, by: -8) {
            message.append(UInt8((bitLength >> UInt64(shift)) & 0xff))
        }

        func rotateRight(_ value: UInt32, _ count: UInt32) -> UInt32 {
            (value >> count) | (value << (32 - count))
        }

        for chunkStart in stride(from: 0, to: message.count, by: 64) {
            var w = [UInt32](repeating: 0, count: 64)
            for index in 0..<16 {
                let offset = chunkStart + index * 4
                w[index] = (UInt32(message[offset]) << 24)
                    | (UInt32(message[offset + 1]) << 16)
                    | (UInt32(message[offset + 2]) << 8)
                    | UInt32(message[offset + 3])
            }
            for index in 16..<64 {
                let s0 = rotateRight(w[index - 15], 7)
                    ^ rotateRight(w[index - 15], 18) ^ (w[index - 15] >> 3)
                let s1 = rotateRight(w[index - 2], 17)
                    ^ rotateRight(w[index - 2], 19) ^ (w[index - 2] >> 10)
                w[index] = w[index - 16] &+ s0 &+ w[index - 7] &+ s1
            }
            var a = h[0], b = h[1], c = h[2], d = h[3]
            var e = h[4], f = h[5], g = h[6], hh = h[7]
            for index in 0..<64 {
                let s1 = rotateRight(e, 6) ^ rotateRight(e, 11) ^ rotateRight(e, 25)
                let ch = (e & f) ^ (~e & g)
                let temp1 = hh &+ s1 &+ ch &+ k[index] &+ w[index]
                let s0 = rotateRight(a, 2) ^ rotateRight(a, 13) ^ rotateRight(a, 22)
                let maj = (a & b) ^ (a & c) ^ (b & c)
                let temp2 = s0 &+ maj
                hh = g; g = f; f = e
                e = d &+ temp1
                d = c; c = b; b = a
                a = temp1 &+ temp2
            }
            h[0] = h[0] &+ a; h[1] = h[1] &+ b; h[2] = h[2] &+ c; h[3] = h[3] &+ d
            h[4] = h[4] &+ e; h[5] = h[5] &+ f; h[6] = h[6] &+ g; h[7] = h[7] &+ hh
        }

        return h.flatMap { value in
            [UInt8((value >> 24) & 0xff), UInt8((value >> 16) & 0xff),
             UInt8((value >> 8) & 0xff), UInt8(value & 0xff)]
        }
    }
}
