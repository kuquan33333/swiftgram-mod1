import Foundation
import SGBusinessCore

/// Kho file staged cho job gửi media Zalo.
///
/// Job bền vững chỉ giữ `attachmentRef` (mã job), dữ liệu file nằm ở
/// Application Support để restart app vẫn gửi được job đang xếp và
/// gửi lại tay được job `failed` (chắc chắn chưa gửi). Job thành công
/// thì xoá file ngay; job `unknown` giữ file chờ xử lý tay, tuyệt đối
/// không tự gửi lại. Ref chỉ nhận dạng UUID nên payload hỏng/gian
/// không trỏ ra ngoài thư mục outbox được.
public struct SGZaloMediaOutbox: Sendable {
    public let baseDirectory: URL

    public init(baseDirectory: URL? = nil) {
        if let baseDirectory {
            self.baseDirectory = baseDirectory
        } else {
            let support = FileManager.default.urls(
                for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory())
            self.baseDirectory = support.appendingPathComponent(
                "sg-zalo-media-outbox", isDirectory: true)
        }
    }

    private struct ManifestEntry: Codable {
        var fileName: String
        var storedName: String
        var byteCount: Int
        var imageWidth: Int?
        var imageHeight: Int?
    }

    private func directory(forRef ref: String) -> URL? {
        // Ref hợp lệ duy nhất là UUID của job đã xếp.
        guard UUID(uuidString: ref) != nil else { return nil }
        return baseDirectory.appendingPathComponent(ref, isDirectory: true)
    }

    /// Ghi file của một job vào outbox. Ghi vào thư mục tạm rồi đổi tên
    /// nguyên tử: app chết giữa chừng không để lại lô file nửa vời mà
    /// job lại tưởng đủ. Ném lỗi thì không để lại thư mục của ref này.
    public func stage(ref: String, attachments: [SGZaloMediaAttachment]) throws {
        guard let directory = directory(forRef: ref), !attachments.isEmpty else {
            throw SGZaloTransportError.rejected("media-outbox-bad-ref")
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
                let ext = (attachment.fileName as NSString).pathExtension.lowercased()
                let safeExt = ext.filter { $0.isLetter || $0.isNumber }
                let storedName = safeExt.isEmpty ? "\(index)" : "\(index).\(safeExt)"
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
            let manifestData = try JSONEncoder().encode(manifest)
            try manifestData.write(
                to: staging.appendingPathComponent("manifest.json"),
                options: [.atomic])
            // Ref trùng thư mục cũ (xếp lại tay): thay hẳn, không trộn file.
            if fileManager.fileExists(atPath: directory.path) {
                try fileManager.removeItem(at: directory)
            }
            try fileManager.moveItem(at: staging, to: directory)
        } catch {
            try? fileManager.removeItem(at: staging)
            throw error
        }
    }

    /// Đọc lại file staged. Thiếu manifest/file, lệch dung lượng hoặc
    /// tên lưu trữ chứa đường dẫn đều là lỗi rõ ràng trước khi chạm
    /// mạng (job `failed`, không phải `unknown`).
    public func load(ref: String) throws -> [SGZaloMediaAttachment] {
        guard let directory = directory(forRef: ref) else {
            throw SGZaloTransportError.rejected("media-outbox-bad-ref")
        }
        let manifestData: Data
        do {
            manifestData = try Data(
                contentsOf: directory.appendingPathComponent("manifest.json"))
        } catch {
            throw SGZaloTransportError.rejected("media-outbox-missing")
        }
        guard let manifest = try? JSONDecoder().decode(
            [ManifestEntry].self, from: manifestData), !manifest.isEmpty else {
            throw SGZaloTransportError.rejected("media-outbox-missing")
        }
        return try manifest.map { entry in
            guard !entry.storedName.contains("/"), !entry.storedName.contains("\\"),
                  entry.storedName != "..", entry.storedName != ".",
                  !entry.fileName.isEmpty else {
                throw SGZaloTransportError.rejected("media-outbox-missing")
            }
            let data: Data
            do {
                data = try Data(
                    contentsOf: directory.appendingPathComponent(entry.storedName))
            } catch {
                throw SGZaloTransportError.rejected("media-outbox-missing")
            }
            guard data.count == entry.byteCount, !data.isEmpty else {
                throw SGZaloTransportError.rejected("media-outbox-missing")
            }
            return SGZaloMediaAttachment(
                fileName: entry.fileName, data: data,
                imageWidth: entry.imageWidth, imageHeight: entry.imageHeight)
        }
    }

    public func contains(ref: String) -> Bool {
        guard let directory = directory(forRef: ref) else { return false }
        return FileManager.default.fileExists(
            atPath: directory.appendingPathComponent("manifest.json").path)
    }

    /// Xoá file staged của một job (đã gửi xong, xử lý tay xong, xoá
    /// nick). Ref không hợp lệ thì không chạm gì.
    public func remove(ref: String) {
        guard let directory = directory(forRef: ref) else { return }
        try? FileManager.default.removeItem(at: directory)
    }

    /// Xoá toàn bộ file staged (xoá toàn bộ dữ liệu Business).
    public func removeAll() {
        try? FileManager.default.removeItem(at: baseDirectory)
    }
}
