import Foundation

/// Shared feature flags. A failed stop/write remains fail-closed in this
/// process. A successful explicit enable is required to clear the latch.
public final class ToolsFlagsStore {
    private struct Snapshot: Codable {
        var version = 1
        var masterEnabled: Bool = false
        var enabledModules: [String] = []
    }
    private static let lock = NSLock()
    private static var stoppedPaths = Set<String>()
    private let file: URL
    public init(directory: URL) {
        self.file = directory.appendingPathComponent("flags.json").standardizedFileURL
    }
    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        Self.lock.lock(); defer { Self.lock.unlock() }; return try body()
    }
    private func load() throws -> Snapshot {
        let handle: FileHandle
        do { handle = try FileHandle(forReadingFrom: file) }
        catch let e as NSError where e.domain == NSCocoaErrorDomain && (e.code == NSFileReadNoSuchFileError || e.code == NSFileNoSuchFileError) {
            return Snapshot()
        }
        defer { try? handle.close() }
        let data = try handle.read(upToCount: 65537) ?? Data()
        guard data.count <= 65536 else { throw CRMError.tooLarge }
        let snapshot = try JSONDecoder().decode(Snapshot.self, from: data)
        guard snapshot.version == 1 else { throw CRMError.unsupportedVersion }
        return snapshot
    }
    private func write(_ flags: ToolsFeatureFlags) throws {
        let snapshot = Snapshot(masterEnabled: flags.masterEnabled,
                                enabledModules: flags.enabledModules.map(\.rawValue).sorted())
        let data = try JSONEncoder().encode(snapshot)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(iOS)
        try data.write(to: file, options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: file, options: .atomic)
        #endif
    }
    public func flags() throws -> ToolsFeatureFlags {
        try locked {
            do {
                let snapshot = try load()
                return ToolsFeatureFlags(masterEnabled: snapshot.masterEnabled && !Self.stoppedPaths.contains(file.path),
                                         enabledModules: Set(snapshot.enabledModules.compactMap(ToolsModule.init(rawValue:))))
            } catch {
                Self.stoppedPaths.insert(file.path)
                throw error
            }
        }
    }
    public func isStoppedInProcess() -> Bool {
        locked { Self.stoppedPaths.contains(file.path) }
    }
    /// A module edit must not silently turn the master switch back on.
    /// Only the explicit master-enable control may pass allowEnable=true.
    @discardableResult public func save(_ requested: ToolsFeatureFlags, allowEnable: Bool = true) throws -> ToolsFeatureFlags {
        try locked {
            var flags = requested
            do {
                if !allowEnable && flags.masterEnabled {
                    let previous = try load()
                    if !previous.masterEnabled || Self.stoppedPaths.contains(file.path) {
                        flags.masterEnabled = false
                    }
                }
                if !flags.masterEnabled { Self.stoppedPaths.insert(file.path) }
                try write(flags)
                if flags.masterEnabled { Self.stoppedPaths.remove(file.path) }
                return flags
            } catch {
                Self.stoppedPaths.insert(file.path)
                throw error
            }
        }
    }
    /// Change only the requested module using the latest persisted choices.
    /// Editing a module cannot clear an emergency-stop latch or enable master.
    @discardableResult public func setModule(_ module: ToolsModule, enabled: Bool) throws -> ToolsFeatureFlags {
        try locked {
            do {
                let snapshot = try load()
                var flags = ToolsFeatureFlags(masterEnabled: snapshot.masterEnabled && !Self.stoppedPaths.contains(file.path),
                    enabledModules: Set(snapshot.enabledModules.compactMap(ToolsModule.init(rawValue:))))
                if enabled { flags.enabledModules.insert(module) }
                else { flags.enabledModules.remove(module) }
                try write(flags)
                if !flags.masterEnabled { Self.stoppedPaths.insert(file.path) }
                return flags
            } catch {
                Self.stoppedPaths.insert(file.path)
                throw error
            }
        }
    }

    /// Explicit master enable preserves the latest independently edited choices.
    @discardableResult public func enableMaster() throws -> ToolsFeatureFlags {
        try locked {
            do {
                let snapshot = try load()
                let flags = ToolsFeatureFlags(masterEnabled: true,
                    enabledModules: Set(snapshot.enabledModules.compactMap(ToolsModule.init(rawValue:))))
                try write(flags)
                Self.stoppedPaths.remove(file.path)
                return flags
            } catch {
                Self.stoppedPaths.insert(file.path)
                throw error
            }
        }
    }

    /// Atomic read/modify/write: preserves module choices, even if another
    /// controller was holding an older copy. On failure the latch remains.
    public func killSwitch() throws {
        try locked {
            Self.stoppedPaths.insert(file.path)
            let snapshot = try load()
            try write(ToolsFeatureFlags(masterEnabled: false,
                                       enabledModules: Set(snapshot.enabledModules.compactMap(ToolsModule.init(rawValue:)))))
        }
    }
    public func isEnabled(_ module: ToolsModule) -> Bool {
        (try? flags())?.isEnabled(module) ?? false
    }
}
