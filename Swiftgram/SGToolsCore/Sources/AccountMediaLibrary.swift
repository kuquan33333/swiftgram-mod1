import Foundation

/// Local-only media library. References are opaque names within one account.
public final class AccountMediaLibrary {
    public enum Failure: Error, Equatable { case invalidFile, invalidReference, limitExceeded }
    public static let maximumFileBytes = 64 * 1024 * 1024
    public static let maximumAccountBytes = 512 * 1024 * 1024
    public static let maximumFiles = 200
    private static let lock = NSLock()
    private let directory: URL

    public init(base: URL, accountID: Int64) {
        self.directory = base.appendingPathComponent("account-\(accountID)", isDirectory: true)
    }

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        Self.lock.lock(); defer { Self.lock.unlock() }; return try body()
    }

    private func isReference(_ reference: String) -> Bool {
        let parts = reference.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 1 || parts.count == 2, UUID(uuidString: String(parts[0])) != nil else { return false }
        return parts.count == 1 || (!parts[1].isEmpty && parts[1].count <= 12 && parts[1].utf8.allSatisfy { (48...57).contains($0) || (97...122).contains($0) })
    }

    private func ensureDirectory() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else { throw Failure.invalidFile }
        #if os(iOS)
        var protectedDirectory = directory
        var settings = URLResourceValues(); settings.isExcludedFromBackup = true
        try protectedDirectory.setResourceValues(settings)
        #endif
    }

    public func importFile(_ source: URL) throws -> String {
        try locked {
            let values = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true, let size = values.fileSize, size > 0 else { throw Failure.invalidFile }
            guard size <= Self.maximumFileBytes else { throw Failure.limitExceeded }
            try ensureDirectory()
            let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard files.count < Self.maximumFiles else { throw Failure.limitExceeded }
            var occupied = 0
            for file in files {
                let info = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                guard isReference(file.lastPathComponent), info.isRegularFile == true, info.isSymbolicLink != true, let bytes = info.fileSize, bytes >= 0, bytes <= Self.maximumAccountBytes - occupied else { throw Failure.invalidFile }
                occupied += bytes
            }
            guard size <= Self.maximumAccountBytes - occupied else { throw Failure.limitExceeded }
            let ext = source.pathExtension.lowercased()
            let safeExtension = !ext.isEmpty && ext.count <= 12 && ext.utf8.allSatisfy { (48...57).contains($0) || (97...122).contains($0) }
            let name = UUID().uuidString + (safeExtension ? "." + ext : "")
            let destination = directory.appendingPathComponent(name)
            let handle = try FileHandle(forReadingFrom: source)
            defer { try? handle.close() }
            let available = min(Self.maximumFileBytes, Self.maximumAccountBytes - occupied)
            // Read at most the allowed size plus one byte; reject a file that
            // grew or changed since preview, rather than copying without bound.
            var data = Data()
            while data.count <= available {
                let requested = min(1024 * 1024, available + 1 - data.count)
                guard requested > 0, let chunk = try handle.read(upToCount: requested), !chunk.isEmpty else { break }
                data.append(chunk)
            }
            guard data.count == size, data.count <= available else { throw Failure.invalidFile }
            #if os(iOS)
            try data.write(to: destination, options: [.atomic, .completeFileProtection])
            #else
            try data.write(to: destination, options: .atomic)
            #endif
            return name
        }
    }

    public func resolve(_ reference: String) throws -> URL {
        try locked {
            guard isReference(reference) else { throw Failure.invalidReference }
            let dir = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard dir.isDirectory == true, dir.isSymbolicLink != true else { throw Failure.invalidFile }
            let file = directory.appendingPathComponent(reference)
            let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else { throw Failure.invalidFile }
            return file
        }
    }

    /// Explicit account-data erase only. Never deletes the shared legacy folder.
    public func purge() throws {
        try locked {
            guard FileManager.default.fileExists(atPath: directory.path) else { return }
            let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink != true else { throw Failure.invalidFile }
            try FileManager.default.removeItem(at: directory)
        }
    }
}
