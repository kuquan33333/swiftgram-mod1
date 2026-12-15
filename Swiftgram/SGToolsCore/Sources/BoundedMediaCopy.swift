import Foundation

/// Stream into a protected sibling file; publish its final name only after
/// validating the exact byte count. Never accumulate a whole media file in RAM.
enum BoundedMediaCopy {
    enum Failure: Error { case invalidSize, cannotCreateTemporaryFile }
    static let chunkSize = 1024 * 1024
    private static let stagingPrefix = ".sg-import-"

    /// This namespace cannot overlap existing UUID-based media references.
    static func isStagingName(_ name: String) -> Bool {
        guard name.hasPrefix(stagingPrefix), name.hasSuffix(".sgpart") else { return false }
        let identifier = name.dropFirst(stagingPrefix.count).dropLast(".sgpart".count)
        return UUID(uuidString: String(identifier)) != nil
    }

    static func copy(source: URL, destination: URL, expectedBytes: Int) throws {
        guard expectedBytes > 0, expectedBytes < Int.max else { throw Failure.invalidSize }
        let fm = FileManager.default
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(stagingPrefix + UUID().uuidString + ".sgpart")
        #if os(iOS)
        let attributes: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.complete]
        #else
        let attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o600]
        #endif
        guard fm.createFile(atPath: temporary.path, contents: nil, attributes: attributes) else { throw Failure.cannotCreateTemporaryFile }
        defer { try? fm.removeItem(at: temporary) }
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let output = try FileHandle(forWritingTo: temporary)
        defer { try? output.close() }
        var written = 0
        while true {
            let requested = min(chunkSize, expectedBytes - written + 1)
            guard let chunk = try input.read(upToCount: requested), !chunk.isEmpty else { break }
            guard chunk.count <= expectedBytes - written else { throw Failure.invalidSize }
            try output.write(contentsOf: chunk)
            written += chunk.count
        }
        guard written == expectedBytes else { throw Failure.invalidSize }
        try output.synchronize()
        try output.close()
        try fm.moveItem(at: temporary, to: destination)
    }
}
