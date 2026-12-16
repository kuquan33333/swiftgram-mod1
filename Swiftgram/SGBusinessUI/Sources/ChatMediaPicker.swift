import Foundation
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import SGBusinessCore

// MARK: - Chọn ảnh/video + đọc file cho composer chat
//
// Quyền riêng tư:
// - Ảnh/video dùng PHPicker (iOS 14+): trình chọn chạy ngoài tiến
//   trình, người dùng tự chọn từng mục, app KHÔNG xin quyền thư viện
//   ảnh (không cần NSPhotoLibraryUsageDescription cho đường này) và
//   không thấy ảnh chưa chọn. Không dùng PHPhotoLibrary.
// - File dùng trình chọn Files của hệ thống: chỉ đọc đúng file đã
//   chọn qua security-scoped URL, không xin quyền thư mục.
// Chọn xong chỉ đưa vào preview của composer, chưa gửi ngay.

/// Đọc dữ liệu đính kèm từ item provider / URL file thành draft.
/// Lỗi từng mục được gom thành một câu rõ ràng, mục tốt vẫn giữ.
enum SGChatAttachmentLoader {
    struct LoadResult: Sendable {
        var drafts: [SGMediaAttachmentDraft] = []
        var error: String?
    }

    /// Đọc file từ Files (security-scoped). Chạy ngoài main thread:
    /// file lớn đọc đồng bộ ở đây, UI chỉ nhận draft đã xong.
    static func loadFiles(urls: [URL]) -> LoadResult {
        var result = LoadResult()
        var problems: [String] = []
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let values = try url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
                if values.isDirectory == true {
                    problems.append("\(url.lastPathComponent) là thư mục, hãy chọn từng file.")
                    continue
                }
                if let size = values.fileSize, size > SGMediaAttachmentDraft.maxFileBytes {
                    problems.append(
                        "File \(url.lastPathComponent) nặng \(SGMediaAttachmentDraft.sizeText(size)), vượt trần an toàn \(SGMediaAttachmentDraft.sizeText(SGMediaAttachmentDraft.maxFileBytes)) của app.")
                    continue
                }
                let data = try Data(contentsOf: url)
                let ext = url.pathExtension.lowercased()
                let fileName = SGMediaAttachmentDraft.sanitizedFileName(
                    url.lastPathComponent, fallbackExtension: ext)
                let size = imagePixelSize(data: data, fileExtension: ext)
                result.drafts.append(SGMediaAttachmentDraft(
                    fileName: fileName, data: data,
                    imageWidth: size?.width, imageHeight: size?.height))
            } catch {
                problems.append("Không đọc được \(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        result.error = problems.isEmpty ? nil : problems.joined(separator: "\n")
        return result
    }

    /// Kích thước pixel của ảnh/GIF từ dữ liệu; nil nếu không phải ảnh
    /// đọc được. Transport Zalo bắt buộc width/height cho ảnh/GIF.
    static func imagePixelSize(
        data: Data, fileExtension: String
    ) -> (width: Int, height: Int)? {
        guard ["jpg", "jpeg", "png", "webp", "gif", "heic", "heif"]
            .contains(fileExtension),
              let image = UIImage(data: data) else { return nil }
        let width = Int((image.size.width * image.scale).rounded())
        let height = Int((image.size.height * image.scale).rounded())
        guard width > 0, height > 0 else { return nil }
        return (width, height)
    }
}

/// Hộp chỉ-đọc cho NSItemProvider (không Sendable) khi chuyển sang
/// Task nạp dữ liệu; provider không bị sửa, chỉ load tuần tự.
private final class SGItemProviderBox: @unchecked Sendable {
    let providers: [NSItemProvider]
    init(providers: [NSItemProvider]) { self.providers = providers }
}

/// PHPicker bọc SwiftUI. Huỷ chọn chỉ đóng sheet, không đụng nội
/// dung/preview đang có trong composer.
struct SGChatPhotoPicker: UIViewControllerRepresentable {
    var selectionLimit: Int
    var onFinish: ([SGMediaAttachmentDraft], String?) -> Void
    var onCancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var configuration = PHPickerConfiguration()
        configuration.selectionLimit = max(1, selectionLimit)
        configuration.filter = .any(of: [.images, .videos])
        // Không gắn photoLibrary: không xin quyền, không lấy asset ID.
        configuration.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(
        _ uiViewController: PHPickerViewController, context: Context
    ) {
        context.coordinator.parent = self
    }

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        var parent: SGChatPhotoPicker

        init(parent: SGChatPhotoPicker) { self.parent = parent }

        func picker(
            _ picker: PHPickerViewController,
            didFinishPicking results: [PHPickerResult]
        ) {
            guard !results.isEmpty else {
                parent.onCancel()
                return
            }
            // NSItemProvider không Sendable: bọc hộp chỉ-đọc để Task
            // @Sendable không bắt trực tiếp mảng provider (cảnh báo
            // concurrency thành lỗi với -warnings-as-errors). Provider
            // chỉ được đọc tuần tự trong Task này.
            let providers = SGItemProviderBox(
                providers: results.map(\.itemProvider))
            let onFinish = parent.onFinish
            Task {
                var drafts: [SGMediaAttachmentDraft] = []
                var problems: [String] = []
                // Tuần tự để giữ đúng thứ tự người dùng đã chọn.
                for (index, provider) in providers.providers.enumerated() {
                    do {
                        drafts.append(try await Self.loadDraft(
                            provider: provider, index: index))
                    } catch {
                        problems.append(
                            "Không đọc được mục \(index + 1) đã chọn: \(error.localizedDescription)")
                    }
                }
                let error = problems.isEmpty ? nil : problems.joined(separator: "\n")
                await MainActor.run { onFinish(drafts, error) }
            }
        }

        private enum LoadError: LocalizedError {
            case unsupported
            case unreadable
            var errorDescription: String? {
                switch self {
                case .unsupported: return "định dạng này chưa gửi được trong app"
                case .unreadable: return "không đọc được dữ liệu"
                }
            }
        }

        private static func loadDraft(
            provider: NSItemProvider, index: Int
        ) async throws -> SGMediaAttachmentDraft {
            let suggested = provider.suggestedName ?? ""
            // GIF giữ nguyên dữ liệu để không mất chuyển động.
            if provider.hasItemConformingToTypeIdentifier(UTType.gif.identifier) {
                let data = try await loadData(provider, type: .gif)
                return makeImageDraft(
                    suggestedName: suggested, fallbackBase: "anh-\(index + 1)",
                    ext: "gif", data: data)
            }
            if provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier) {
                return try await loadMovie(provider, suggestedName: suggested, index: index)
            }
            // Ảnh tĩnh: ưu tiên định dạng gốc Zalo nhận là ảnh.
            for (type, ext) in [(UTType.jpeg, "jpg"), (UTType.png, "png"),
                                (UTType.webP, "webp")] {
                if provider.hasItemConformingToTypeIdentifier(type.identifier) {
                    let data = try await loadData(provider, type: type)
                    return makeImageDraft(
                        suggestedName: suggested, fallbackBase: "anh-\(index + 1)",
                        ext: ext, data: data)
                }
            }
            // HEIC/HEIF (ảnh iPhone mặc định): Zalo không nhận là ảnh
            // theo đuôi này nên chuyển JPEG ngay trên máy trước khi gửi.
            for type in [UTType.heic, UTType.heif] {
                if provider.hasItemConformingToTypeIdentifier(type.identifier) {
                    let data = try await loadData(provider, type: type)
                    guard let image = UIImage(data: data),
                          let jpeg = image.jpegData(compressionQuality: 0.9) else {
                        throw LoadError.unreadable
                    }
                    return makeImageDraft(
                        suggestedName: suggested, fallbackBase: "anh-\(index + 1)",
                        ext: "jpg", data: jpeg)
                }
            }
            if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                // Định dạng ảnh lạ: thử nạp UIImage rồi xuất JPEG.
                let jpeg = try await loadImageJPEG(provider)
                return makeImageDraft(
                    suggestedName: suggested, fallbackBase: "anh-\(index + 1)",
                    ext: "jpg", data: jpeg)
            }
            throw LoadError.unsupported
        }

        private static func makeImageDraft(
            suggestedName: String, fallbackBase: String, ext: String, data: Data
        ) -> SGMediaAttachmentDraft {
            let base = suggestedName.isEmpty
                ? fallbackBase
                : (suggestedName as NSString).deletingPathExtension
            let fileName = SGMediaAttachmentDraft.sanitizedFileName(
                "\(base).\(ext)", fallbackExtension: ext)
            let size = SGChatAttachmentLoader.imagePixelSize(
                data: data, fileExtension: ext)
            return SGMediaAttachmentDraft(
                fileName: fileName, data: data,
                imageWidth: size?.width, imageHeight: size?.height)
        }

        private static func loadMovie(
            _ provider: NSItemProvider, suggestedName: String, index: Int
        ) async throws -> SGMediaAttachmentDraft {
            // MP4 gửi đúng đường video của Zalo; MOV/M4V transport gửi
            // như file đính kèm (preview ghi rõ loại Video).
            let (data, ext) = try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<(Data, String), Error>) in
                provider.loadFileRepresentation(
                    forTypeIdentifier: UTType.movie.identifier
                ) { url, error in
                    if let error {
                        continuation.resume(throwing: error)
                        return
                    }
                    guard let url else {
                        continuation.resume(throwing: LoadError.unreadable)
                        return
                    }
                    // URL tạm bị hệ thống xoá sau callback: đọc ngay tại đây.
                    do {
                        let size = (try? url.resourceValues(
                            forKeys: [.fileSizeKey]))?.fileSize ?? 0
                        guard size <= SGMediaAttachmentDraft.maxFileBytes else {
                            continuation.resume(throwing: LoadError.unsupported)
                            return
                        }
                        let data = try Data(contentsOf: url)
                        let ext = url.pathExtension.lowercased()
                        continuation.resume(
                            returning: (data, ext.isEmpty ? "mp4" : ext))
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
            let base = suggestedName.isEmpty
                ? "video-\(index + 1)"
                : (suggestedName as NSString).deletingPathExtension
            let fileName = SGMediaAttachmentDraft.sanitizedFileName(
                "\(base).\(ext)", fallbackExtension: ext)
            return SGMediaAttachmentDraft(fileName: fileName, data: data)
        }

        private static func loadData(
            _ provider: NSItemProvider, type: UTType
        ) async throws -> Data {
            try await withCheckedThrowingContinuation { continuation in
                provider.loadDataRepresentation(
                    forTypeIdentifier: type.identifier
                ) { data, error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else if let data, !data.isEmpty {
                        continuation.resume(returning: data)
                    } else {
                        continuation.resume(throwing: LoadError.unreadable)
                    }
                }
            }
        }

        private static func loadImageJPEG(
            _ provider: NSItemProvider
        ) async throws -> Data {
            try await withCheckedThrowingContinuation { continuation in
                provider.loadObject(ofClass: UIImage.self) { object, error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else if let image = object as? UIImage,
                              let jpeg = image.jpegData(compressionQuality: 0.9) {
                        continuation.resume(returning: jpeg)
                    } else {
                        continuation.resume(throwing: LoadError.unreadable)
                    }
                }
            }
        }
    }
}
