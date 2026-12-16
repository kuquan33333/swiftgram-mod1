import Foundation

/// Media/file/link khách gửi đến, đã chuẩn hoá từ payload Zalo/Fanpage
/// để màn chat hiển thị thumbnail + nhãn + mở link an toàn.
///
/// An toàn link: chỉ giữ URL https có host, không user/password,
/// không ký tự điều khiển/khoảng trắng, độ dài có trần. URL không
/// đạt (http, javascript:, data:, file:, host rỗng...) bị bỏ khỏi
/// model ngay lúc tạo — UI không bao giờ nhận link chưa kiểm tra
/// để mở, và lịch sử chat lưu trên máy cũng không chứa link độc.
/// Nội dung file không tải về máy ở tầng này: thumbnail/mở link do
/// UI quyết định, file lớn không tự tải.
public struct SGIncomingMediaAttachment: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        case image
        case video
        case audio
        case file
        case sticker
        case gif
        case link
        case other

        public var label: String {
            switch self {
            case .image: return "Ảnh"
            case .video: return "Video"
            case .audio: return "Ghi âm"
            case .file: return "File"
            case .sticker: return "Nhãn dán"
            case .gif: return "GIF"
            case .link: return "Liên kết"
            case .other: return "Đính kèm"
            }
        }

        /// SF Symbol cho nhãn/thumbnail dự phòng ở UI.
        public var systemImage: String {
            switch self {
            case .image, .gif, .sticker: return "photo.fill"
            case .video: return "video.fill"
            case .audio: return "waveform"
            case .file: return "doc.fill"
            case .link: return "link"
            case .other: return "paperclip"
            }
        }

        /// Loại có thumbnail xem trước được trong bong bóng.
        public var showsThumbnail: Bool {
            switch self {
            case .image, .video, .gif, .sticker, .link: return true
            case .audio, .file, .other: return false
            }
        }
    }

    public var id: String
    public var kind: Kind
    /// Tên file/tiêu đề phía nền tảng cấp (đã cắt ngắn, bỏ ký tự
    /// điều khiển). Nil thì UI hiện nhãn loại.
    public var title: String?
    /// URL nội dung đầy đủ, chỉ https an toàn (xem `safeURLString`).
    public var urlString: String?
    /// URL thumbnail, cùng cổng an toàn. Nil thì UI dùng biểu tượng.
    public var thumbnailURLString: String?
    public var width: Int?
    public var height: Int?
    public var sizeBytes: Int64?
    public var durationSeconds: Int?

    public static let maxURLLength = 4096
    public static let maxTitleLength = 200
    public static let maxPerMessage = 10

    public init(
        id: String,
        kind: Kind,
        title: String? = nil,
        urlString: String? = nil,
        thumbnailURLString: String? = nil,
        width: Int? = nil,
        height: Int? = nil,
        sizeBytes: Int64? = nil,
        durationSeconds: Int? = nil
    ) {
        self.id = String(id.prefix(200))
        self.kind = kind
        self.title = Self.cleanedTitle(title)
        self.urlString = Self.safeURLString(urlString)
        self.thumbnailURLString = Self.safeURLString(thumbnailURLString)
        self.width = width.flatMap { (1...100_000).contains($0) ? $0 : nil }
        self.height = height.flatMap { (1...100_000).contains($0) ? $0 : nil }
        self.sizeBytes = sizeBytes.flatMap { $0 > 0 ? $0 : nil }
        self.durationSeconds = durationSeconds.flatMap { $0 > 0 ? $0 : nil }
    }

    // Decode cũng phải qua cổng an toàn: bản ghi lịch sử cũ/bị sửa
    // không được đưa link http/javascript vào UI qua đường Codable.
    private enum CodingKeys: String, CodingKey {
        case id, kind, title, urlString, thumbnailURLString
        case width, height, sizeBytes, durationSeconds
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try c.decodeIfPresent(String.self, forKey: .id) ?? "",
            kind: try c.decodeIfPresent(Kind.self, forKey: .kind) ?? .other,
            title: try c.decodeIfPresent(String.self, forKey: .title),
            urlString: try c.decodeIfPresent(String.self, forKey: .urlString),
            thumbnailURLString: try c.decodeIfPresent(
                String.self, forKey: .thumbnailURLString),
            width: try c.decodeIfPresent(Int.self, forKey: .width),
            height: try c.decodeIfPresent(Int.self, forKey: .height),
            sizeBytes: try c.decodeIfPresent(Int64.self, forKey: .sizeBytes),
            durationSeconds: try c.decodeIfPresent(
                Int.self, forKey: .durationSeconds))
    }

    public var url: URL? { urlString.flatMap(URL.init(string:)) }
    public var thumbnailURL: URL? {
        thumbnailURLString.flatMap(URL.init(string:))
            ?? (kind == .image || kind == .gif || kind == .sticker ? url : nil)
    }

    /// Host của link để UI hiện rõ đích đến trước khi mở.
    public var urlHost: String? { url?.host }

    /// Dòng phụ dưới nhãn: tên file · dung lượng · thời lượng.
    public var detailText: String? {
        var parts: [String] = []
        if let title, !title.isEmpty { parts.append(title) }
        if let sizeBytes {
            parts.append(SGMediaAttachmentDraft.sizeText(Int(clamping: sizeBytes)))
        }
        if let durationSeconds {
            parts.append(String(
                format: "%d:%02d", durationSeconds / 60, durationSeconds % 60))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Tóm tắt hộp thư cho tin media đến: "[Ảnh] chú thích/tên file".
    public static func previewText(
        attachments: [SGIncomingMediaAttachment], caption: String
    ) -> String {
        guard let first = attachments.first else { return caption }
        let label = attachments.count > 1
            ? "\(first.kind.label) · \(attachments.count) file"
            : first.kind.label
        let cleanCaption = caption.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanCaption.isEmpty { return "[\(label)] \(cleanCaption)" }
        if let title = first.title, !title.isEmpty {
            return "[\(label)] \(title)"
        }
        return "[\(label)]"
    }

    /// Cắt lô về trần mỗi tin, bỏ mục trùng id rỗng liên tiếp.
    public static func normalized(
        _ attachments: [SGIncomingMediaAttachment]
    ) -> [SGIncomingMediaAttachment] {
        Array(attachments.prefix(maxPerMessage))
    }

    static func cleanedTitle(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let cleaned = raw.unicodeScalars
            .filter { !CharacterSet.controlCharacters.contains($0) }
            .map(Character.init)
        let text = String(cleaned)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        return String(text.prefix(maxTitleLength))
    }

    /// Chỉ https + host thật + không thông tin đăng nhập nhúng.
    /// Trả chuỗi đã chuẩn hoá (scheme/host thường) hoặc nil.
    public static func safeURLString(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maxURLLength,
              trimmed.rangeOfCharacter(
                from: .whitespacesAndNewlines.union(.controlCharacters)) == nil,
              var components = URLComponents(string: trimmed),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty,
              host.contains(".") || host == "localhost",
              components.user == nil, components.password == nil
        else { return nil }
        components.scheme = "https"
        components.host = host.lowercased()
        return components.url?.absoluteString
    }
}
