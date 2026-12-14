import Foundation

/// A temporary export owned by one share operation, never a shared filename.
public enum PrivateExportFile {
    public enum Failure: Error { case invalidExtension, invalidDirectory }
    private static let lock = NSLock()
    private static var activeDirectories = Set<String>()
    private static let names = Set(["export.json", "export.csv", "export.xlsx"])
    private static let expiration: TimeInterval = 24 * 60 * 60

    private static func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock(); defer { lock.unlock() }; return try body()
    }
    private static func generatedDirectory(_ directory: URL, root: URL) -> Bool {
        let name = directory.lastPathComponent
        return name.hasPrefix("sg-export-") && UUID(uuidString: String(name.dropFirst(10))) != nil &&
            directory.deletingLastPathComponent().standardizedFileURL.path == root.standardizedFileURL.path
    }
    private static func key(_ directory: URL) -> String {
        directory.resolvingSymlinksInPath().standardizedFileURL.path
    }
    /// Refuse directories containing unrelated files, nested directories or symlinks.
    private static func checkedContents(_ directory: URL) throws -> [URL] {
        let info = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard info.isDirectory == true, info.isSymbolicLink != true else { throw Failure.invalidDirectory }
        let children = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard children.count <= 1 else { throw Failure.invalidDirectory }
        for child in children {
            let values = try child.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard names.contains(child.lastPathComponent), values.isRegularFile == true, values.isSymbolicLink != true else { throw Failure.invalidDirectory }
        }
        return children
    }
    /// Remove expired, abandoned temporary exports only. Never remove a share
    /// still owned by this process, user-saved copies or unrelated directories.
    @discardableResult public static func removeExpired(root: URL = FileManager.default.temporaryDirectory, now: Date = Date()) throws -> Int {
        try locked { try removeExpiredLocked(root: root, now: now) }
    }
    private static func removeExpiredLocked(root: URL, now: Date) throws -> Int {
        let entries = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey])
        var removed = 0
        for directory in entries where generatedDirectory(directory, root: root) {
            guard !activeDirectories.contains(key(directory)) else { continue }
            do {
                let children = try checkedContents(directory)
                let dates = try ([directory] + children).map { try $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
                guard dates.allSatisfy({ $0.map { now.timeIntervalSince($0) >= expiration } ?? false }) else { continue }
                try FileManager.default.removeItem(at: directory)
                removed += 1
            } catch {
                // An unfamiliar, inaccessible or concurrently removed entry is
                // not a reason to delete it or block a new export.
                continue
            }
        }
        return removed
    }
    public static func create(_ data: Data, fileExtension: String, root: URL = FileManager.default.temporaryDirectory) throws -> URL {
        guard names.contains("export." + fileExtension) else { throw Failure.invalidExtension }
        return try locked {
            _ = try? removeExpiredLocked(root: root, now: Date())
            let directory = root.appendingPathComponent("sg-export-" + UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let url = directory.appendingPathComponent("export." + fileExtension)
            do {
                #if os(iOS)
                try data.write(to: url, options: [.atomic, .completeFileProtection])
                #else
                try data.write(to: url, options: .atomic)
                #endif
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
                activeDirectories.insert(key(directory))
                return url
            } catch {
                try? FileManager.default.removeItem(at: directory)
                throw error
            }
        }
    }
    /// Only removes a generated export directory under the supplied root.
    public static func remove(_ url: URL, root: URL = FileManager.default.temporaryDirectory) throws {
        try locked {
            let directory = url.deletingLastPathComponent()
            guard generatedDirectory(directory, root: root), names.contains(url.lastPathComponent) else { throw Failure.invalidDirectory }
            let directoryKey = key(directory)
            do {
                let children = try checkedContents(directory)
                guard children.isEmpty || children.first?.lastPathComponent == url.lastPathComponent else { throw Failure.invalidDirectory }
                try FileManager.default.removeItem(at: directory)
                activeDirectories.remove(directoryKey)
            } catch let error as NSError where error.domain == NSCocoaErrorDomain && (error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError) {
                activeDirectories.remove(directoryKey)
                return
            }
        }
    }
}
