import Foundation

/// Một đính kèm người dùng vừa chọn trong composer (ảnh/video/file),
/// trước khi xếp vào hàng đợi gửi. Nằm ở Core để UI chọn file, tầng
/// app xếp job và test Linux dùng chung một hợp đồng + một bộ kiểm tra,
/// thay vì mỗi tầng tự đoán giới hạn.
///
/// Giới hạn ở đây chỉ là trần an toàn bộ nhớ của app (dữ liệu giữ trong
/// RAM khi chọn/gửi như transport hiện tại). Giới hạn thật của Zalo
/// (số file, dung lượng, đuôi cấm) lấy từ settings của server lúc gửi;
/// vượt giới hạn server thì job `failed` kèm lý do, không tự đặt số ở UI.
public struct SGMediaAttachmentDraft: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var fileName: String
    public var data: Data
    /// Bắt buộc với ảnh (jpg/jpeg/png/webp) và GIF khi gửi Zalo.
    public var imageWidth: Int?
    public var imageHeight: Int?

    /// Trần an toàn bộ nhớ của app cho một file / cả lô chọn một lần.
    public static let maxFileBytes = 100 * 1024 * 1024
    public static let maxBatchBytes = 200 * 1024 * 1024
    public static let maxBatchCount = 10

    public init(
        id: UUID = UUID(),
        fileName: String,
        data: Data,
        imageWidth: Int? = nil,
        imageHeight: Int? = nil
    ) {
        self.id = id
        self.fileName = fileName
        self.data = data
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
    }

    public var fileExtension: String {
        (fileName as NSString).pathExtension.lowercased()
    }

    public var isImage: Bool {
        ["jpg", "jpeg", "png", "webp", "gif"].contains(fileExtension)
    }

    public var isVideo: Bool {
        ["mp4", "mov", "m4v"].contains(fileExtension)
    }

    /// Loại đính kèm Messenger Platform (Send API `attachment.type`).
    /// WebP/HEIC không nằm trong loại ảnh Meta nhận nên đi dạng file
    /// (HEIC đã được picker chuyển JPEG từ trước); đuôi lạ cũng là
    /// file thay vì bịa loại ảnh/video.
    public var facebookAttachmentType: String {
        switch fileExtension {
        case "jpg", "jpeg", "png", "gif": return "image"
        case "mp4", "mov", "m4v": return "video"
        case "mp3", "m4a", "wav", "ogg": return "audio"
        default: return "file"
        }
    }

    /// Trần đính kèm Messenger Platform: 25 MB/file. Vượt trần bị
    /// Meta từ chối chắc chắn, chặn trước khi xếp job để bong bóng
    /// báo đúng lý do thay vì job failed khó hiểu.
    public static let facebookMaxFileBytes = 25 * 1024 * 1024

    public static func facebookBatchValidationError(
        _ drafts: [SGMediaAttachmentDraft]
    ) -> String? {
        if let error = batchValidationError(drafts) { return error }
        for draft in drafts where draft.data.count > facebookMaxFileBytes {
            return "File \(draft.fileName) nặng \(sizeText(draft.data.count)), Fanpage chỉ nhận tối đa \(sizeText(facebookMaxFileBytes)) mỗi file. Chọn file nhẹ hơn."
        }
        return nil
    }

    /// Nhãn ngắn cho preview/bong bóng: Ảnh/Video/GIF/File.
    public var kindLabel: String {
        if fileExtension == "gif" { return "GIF" }
        if isImage { return "Ảnh" }
        if isVideo { return "Video" }
        return "File"
    }

    /// Tên file an toàn để đưa vào multipart/lưu staged: bỏ đường dẫn,
    /// dấu ngoặc kép và ký tự xuống dòng (transport từ chối các ký tự
    /// này), giữ phần tên + đuôi gốc.
    public static func sanitizedFileName(_ raw: String, fallbackExtension: String) -> String {
        var name = (raw as NSString).lastPathComponent
        name = name.components(separatedBy: CharacterSet(charactersIn: "\"\r\n/\\"))
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty || name == "." || name == ".." {
            name = "dinh-kem"
        }
        if (name as NSString).pathExtension.isEmpty, !fallbackExtension.isEmpty {
            name += "." + fallbackExtension.lowercased()
        }
        return name
    }

    /// Lý do không gửi được một đính kèm, nil là qua kiểm tra phía app.
    /// Kiểm tra giới hạn server vẫn diễn ra ở transport lúc gửi.
    public var validationError: String? {
        let name = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty || name.contains("\"") || name.contains("\r") || name.contains("\n") {
            return "Tên file không hợp lệ: \(fileName)"
        }
        if data.isEmpty {
            return "File \(fileName) đang trống."
        }
        if fileExtension.isEmpty {
            return "File \(fileName) không có đuôi mở rộng, Zalo không nhận diện được loại file."
        }
        if data.count > Self.maxFileBytes {
            return "File \(fileName) nặng \(Self.sizeText(data.count)), vượt trần an toàn \(Self.sizeText(Self.maxFileBytes)) của app. Chọn file nhẹ hơn."
        }
        if isImage {
            guard let imageWidth, imageWidth > 0, let imageHeight, imageHeight > 0 else {
                return "Không đọc được kích thước của \(fileName). Chọn lại ảnh khác."
            }
        }
        return nil
    }

    /// Lý do không gửi được cả lô, nil là qua kiểm tra phía app.
    public static func batchValidationError(_ drafts: [SGMediaAttachmentDraft]) -> String? {
        if drafts.isEmpty { return "Chưa chọn ảnh/file nào." }
        if drafts.count > maxBatchCount {
            return "Chỉ gửi tối đa \(maxBatchCount) file một lần. Bỏ bớt file rồi thử lại."
        }
        for draft in drafts {
            if let error = draft.validationError { return error }
        }
        let total = drafts.reduce(0) { $0 + $1.data.count }
        if total > maxBatchBytes {
            return "Tổng dung lượng \(sizeText(total)) vượt trần an toàn \(sizeText(maxBatchBytes)) của app. Gửi thành nhiều lượt nhẹ hơn."
        }
        return nil
    }

    /// Nhãn cả lô cho bong bóng/tóm tắt hộp thư.
    public static func batchLabel(_ drafts: [SGMediaAttachmentDraft]) -> String {
        batchLabel(fileNames: drafts.map(\.fileName))
    }

    public static func batchLabel(fileNames: [String]) -> String {
        guard !fileNames.isEmpty else { return "Đính kèm" }
        let labels = Set(fileNames.map {
            SGMediaAttachmentDraft(fileName: $0, data: Data([0])).kindLabel
        })
        if labels.count == 1, let only = labels.first {
            return fileNames.count > 1 && only == "Ảnh" ? "Ảnh" : only
        }
        return "Đính kèm"
    }

    public static func sizeText(_ bytes: Int) -> String {
        let value = Double(max(0, bytes))
        if value < 1024 { return "\(bytes) B" }
        if value < 1024 * 1024 {
            return String(format: "%.0f KB", value / 1024)
        }
        return String(format: "%.1f MB", value / (1024 * 1024))
    }
}
