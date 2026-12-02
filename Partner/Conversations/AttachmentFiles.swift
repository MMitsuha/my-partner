import Foundation
import ImageIO
import UniformTypeIdentifiers

struct ChatAttachment: Identifiable, Codable, Hashable {
    let id: UUID
    let name: String
    let mimeType: String

    var isImage: Bool { mimeType.hasPrefix("image/") }
}

/// Only metadata goes into library.json, which is rewritten as the user types.
struct AttachmentFiles {
    let directory: URL
    private static let byteLimit = 20 * 1024 * 1024
    static let allowedTypes: [UTType] = [.image, .pdf, .plainText, .sourceCode, .json, .xml, .commaSeparatedText,
                                         UTType(filenameExtension: "md") ?? .plainText]

    func url(for attachment: ChatAttachment) -> URL {
        directory.appending(path: attachment.id.uuidString)
    }

    func validateForSending(_ attachments: [ChatAttachment], using connection: Connection) throws {
        guard !attachments.isEmpty else { return }
        let limitsPDFs = connection.api == .responses &&
            URL(string: connection.base)?.host?.lowercased() == "api.openai.com"
        var pdfBytes = 0
        for attachment in attachments {
            guard let values = try? url(for: attachment).resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isReadableKey]),
                  values.isRegularFile == true, values.isReadable == true, let size = values.fileSize else {
                throw PartnerError("无法读取已保存的附件「\(attachment.name)」。")
            }
            if limitsPDFs && attachment.mimeType == "application/pdf" {
                pdfBytes += size
                guard pdfBytes <= 50 * 1024 * 1024 else {
                    throw PartnerError("本话题的 PDF 总大小超过 50 MB，请移除部分附件后再发送。")
                }
            }
        }
    }

    func importFile(_ source: URL) async throws -> ChatAttachment {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        var error: NSError?
        var result: Result<ChatAttachment, Error>?
        NSFileCoordinator().coordinate(readingItemAt: source, options: [], error: &error) { url in
            result = Result {
                let values = try url.resourceValues(forKeys: [.fileSizeKey, .contentTypeKey, .isRegularFileKey])
                guard values.isRegularFile == true, let type = values.contentType else {
                    throw PartnerError("请选择图片、PDF 或文本文件。")
                }
                try checkSize(values.fileSize ?? 0)
                return try save(Data(contentsOf: url, options: .mappedIfSafe), name: source.lastPathComponent, type: type)
            }
        }
        if let error { throw error }
        guard let result else { throw PartnerError("无法读取所选文件。") }
        return try result.get()
    }

    func importPhoto(_ data: Data) async throws -> ChatAttachment {
        try save(data, name: String(localized: "照片"), type: .image)
    }

    private func checkSize(_ size: Int) throws {
        guard size <= Self.byteLimit else { throw PartnerError("单个附件最大为 20 MB。") }
    }

    func save(_ data: Data, name: String, type: UTType) throws -> ChatAttachment {
        try checkSize(data.count)
        guard !data.isEmpty else { throw PartnerError("「\(name)」是空文件。") }
        var content = data
        let mime: String
        if type.conforms(to: .image) {
            (content, mime) = try Self.providerImage(data, name: name)
        } else if type.conforms(to: .pdf) {
            mime = "application/pdf"
        } else {
            guard Self.allowedTypes.contains(where: { type.conforms(to: $0) }),
                  String(data: data, encoding: .utf8) != nil else {
                throw PartnerError("请选择图片、PDF 或 UTF-8 编码的文本文件。")
            }
            mime = "text/plain"
        }
        let attachment = ChatAttachment(id: UUID(), name: name, mimeType: mime)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try content.write(to: url(for: attachment), options: .atomic)
        return attachment
    }

    private static func providerImage(_ data: Data, name: String) throws -> (Data, String) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let identifier = CGImageSourceGetType(source), let type = UTType(identifier as String) else {
            throw PartnerError("无法读取图片「\(name)」。")
        }
        if [UTType.jpeg, .png, .gif, .webP].contains(type), data.count <= 5 * 1024 * 1024,
           CGImageSourceGetCount(source) == 1,
           let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let width = properties[kCGImagePropertyPixelWidth] as? Int,
           let height = properties[kCGImagePropertyPixelHeight] as? Int, max(width, height) <= 8000,
           let mime = type.preferredMIMEType {
            return (data, mime)
        }
        let bytes = NSMutableData()
        guard let image = thumbnail(source, pixels: 2048),
              let output = CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw PartnerError("无法转换图片「\(name)」。")
        }
        CGImageDestinationAddImage(output, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(output) else { throw PartnerError("无法转换图片「\(name)」。") }
        return (bytes as Data, "image/jpeg")
    }

    func thumbnail(for attachment: ChatAttachment) async -> CGImage? {
        guard attachment.isImage, let source = CGImageSourceCreateWithURL(url(for: attachment) as CFURL, nil) else { return nil }
        return Self.thumbnail(source, pixels: 160)
    }

    private static func thumbnail(_ source: CGImageSource, pixels: Int) -> CGImage? {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: pixels]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    func input(for message: Message, api: ProviderAPI) throws -> Item {
        guard let attachments = message.attachments, !attachments.isEmpty else {
            return ["role": message.role, "content": message.context]
        }
        let textType = api == .responses ? "input_text" : "text"
        var blocks: [Item] = []
        for attachment in attachments {
            var data: Data
            do { data = try Data(contentsOf: url(for: attachment), options: .mappedIfSafe) }
            catch { throw PartnerError("无法读取已保存的附件「\(attachment.name)」。") }
            if attachment.mimeType == "text/plain" {
                blocks.append(["type": textType, "text": "\(attachment.name)\n\(String(decoding: data, as: UTF8.self))"])
                continue
            }
            // Older libraries can still contain animations or oversized originals.
            var mime = attachment.mimeType
            if attachment.isImage { (data, mime) = try Self.providerImage(data, name: attachment.name) }
            let base64 = data.base64EncodedString()
            switch api {
            case .responses:
                let uri = "data:\(mime);base64,\(base64)"
                if attachment.isImage {
                    blocks.append(["type": "input_image", "image_url": uri])
                } else {
                    blocks.append(["type": "input_file", "filename": attachment.name, "file_data": uri])
                }
            case .anthropic:
                let source = ["type": "base64", "media_type": mime, "data": base64]
                var block: Item = ["type": attachment.isImage ? "image" : "document", "source": source]
                if !attachment.isImage { block["title"] = attachment.name }
                blocks.append(block)
            }
        }
        if !message.context.isEmpty { blocks.append(["type": textType, "text": message.context]) }
        return ["role": message.role, "content": blocks]
    }
}
