import Foundation

/// A temporary export owned by one share operation, never a shared filename.
public enum PrivateExportFile {
    public enum Failure: Error { case invalidExtension, invalidDirectory }
    public static func create(_ data: Data, fileExtension: String, root: URL = FileManager.default.temporaryDirectory) throws -> URL {
        guard ["json", "csv", "xlsx"].contains(fileExtension) else { throw Failure.invalidExtension }
        let directory = root.appendingPathComponent("sg-export-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let url = directory.appendingPathComponent("export." + fileExtension)
        do {
            #if os(iOS)
            try data.write(to: url, options: [.atomic, .completeFileProtection])
            #else
            try data.write(to: url, options: .atomic)
            #endif
            return url
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }
    /// Only removes a generated export directory under the supplied root.
    public static func remove(_ url: URL, root: URL = FileManager.default.temporaryDirectory) throws {
        let directory = url.deletingLastPathComponent()
        let name = directory.lastPathComponent
        guard name.hasPrefix("sg-export-"), UUID(uuidString: String(name.dropFirst(10))) != nil,
              directory.deletingLastPathComponent().standardizedFileURL.path == root.standardizedFileURL.path,
              ["export.json", "export.csv", "export.xlsx"].contains(url.lastPathComponent) else { throw Failure.invalidDirectory }
        do {
            let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink != true else { throw Failure.invalidDirectory }
            try FileManager.default.removeItem(at: directory)
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && (error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError) {
            return
        }
    }
}
