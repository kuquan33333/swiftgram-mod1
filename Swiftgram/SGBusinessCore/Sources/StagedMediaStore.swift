import Foundation

/// Kho file staged dùng chung cho job gửi media (Fanpage; Zalo có
/// outbox riêng từ trước). Job bền vững chỉ giữ `attachmentRef`
/// (mã job), dữ liệu file nằm ở Application Support để restart app
/// vẫn gửi được job đang xếp và gửi lại tay được job `failed`.
/// Ref chỉ nhận dạng UUID nên payload hỏng/gian không trỏ ra ngoài
/// thư mục kho được. Ghi thư mục tạm rồi đổi tên nguyên tử: app
/// chết giữa chừng không để lại lô file nửa vời.
public struct SGStagedMediaStore: Sendable {
    public let baseDirectory: URL

    public init(directoryName: String, baseDirectory: URL? = nil) {
        if let baseDirectory {
            self.baseDirectory = baseDirectory
        } else {
            let support = FileManager.default.urls(
                for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory())
            self.baseDirectory = support.appendingPathComponent(
                directoryName, isDirectory: true)
        }
    }

    public enum StoreError: Error, Equatable, Sendable {
        case badRef
        case missing
    }

    private struct ManifestEntry: Codable {
        var fileName: String
        var storedName: String
        var byteCount: Int
        var imageWidth: Int?
        var imageHeight: Int?
    }

    private func directory(forRef ref: String) -> URL? {
        guard UUID(uuidString: ref) != nil else { return nil }
        return baseDirectory.appendingPathComponent(ref, isDirectory: true)
    }

    public func stage(ref: String, attachments: [SGMediaAttachmentDraft]) throws {
        guard let directory = directory(forRef: ref), !attachments.isEmpty else {
            throw StoreError.badRef
        }
        let fileManager = FileManager.default
        try fileManager.createDirectory(
            at: baseDirectory, withIntermediateDirectories: true)
        let staging = baseDirectory.appendingPathComponent(
            ".\(ref).staging-\(UUID().uuidString)", isDirectory: true)
        do {
            try fileManager.createDirectory(
                at: staging, withIntermediateDirectories: true)
            var manifest: [ManifestEntry] = []
            for (index, attachment) in attachments.enumerated() {
                let ext = attachment.fileExtension
                    .filter { $0.isLetter || $0.isNumber }
                let storedName = ext.isEmpty ? "\(index)" : "\(index).\(ext)"
                try attachment.data.write(
                    to: staging.appendingPathComponent(storedName),
                    options: [.atomic])
                manifest.append(ManifestEntry(
                    fileName: attachment.fileName,
                    storedName: storedName,
                    byteCount: attachment.data.count,
                    imageWidth: attachment.imageWidth,
                    imageHeight: attachment.imageHeight))
            }
            try JSONEncoder().encode(manifest).write(
                to: staging.appendingPathComponent("manifest.json"),
                options: [.atomic])
            if fileManager.fileExists(atPath: directory.path) {
                try fileManager.removeItem(at: directory)
            }
            try fileManager.moveItem(at: staging, to: directory)
        } catch {
            try? fileManager.removeItem(at: staging)
            throw error
        }
    }

    /// Đọc lại file staged. Thiếu manifest/file, lệch dung lượng
    /// hoặc tên lưu trữ chứa đường dẫn đều là lỗi rõ ràng trước khi
    /// chạm mạng (job `failed`, không phải `unknown`).
    public func load(ref: String) throws -> [SGMediaAttachmentDraft] {
        guard let directory = directory(forRef: ref) else {
            throw StoreError.badRef
        }
        guard let manifestData = try? Data(
            contentsOf: directory.appendingPathComponent("manifest.json")),
              let manifest = try? JSONDecoder().decode(
                [ManifestEntry].self, from: manifestData),
              !manifest.isEmpty else {
            throw StoreError.missing
        }
        return try manifest.map { entry in
            guard !entry.storedName.contains("/"),
                  !entry.storedName.contains("\\"),
                  entry.storedName != "..", entry.storedName != ".",
                  !entry.fileName.isEmpty,
                  let data = try? Data(contentsOf: directory
                    .appendingPathComponent(entry.storedName)),
                  data.count == entry.byteCount, !data.isEmpty else {
                throw StoreError.missing
            }
            return SGMediaAttachmentDraft(
                fileName: entry.fileName, data: data,
                imageWidth: entry.imageWidth, imageHeight: entry.imageHeight)
        }
    }

    public func contains(ref: String) -> Bool {
        guard let directory = directory(forRef: ref) else { return false }
        return FileManager.default.fileExists(
            atPath: directory.appendingPathComponent("manifest.json").path)
    }

    public func remove(ref: String) {
        guard let directory = directory(forRef: ref) else { return }
        try? FileManager.default.removeItem(at: directory)
    }

    public func removeAll() {
        try? FileManager.default.removeItem(at: baseDirectory)
    }
}
