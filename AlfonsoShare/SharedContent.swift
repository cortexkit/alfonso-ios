import Foundation
import UniformTypeIdentifiers
import ImageIO

/// What another app handed the share sheet: a link, text, photos or files.
struct SharedContent: Equatable, Sendable {
    struct File: Equatable, Sendable {
        let name: String
        let byteCount: Int
        let source: ShareFile?
    }

    var link: URL?
    var title: String?
    var text: String?
    var photos: [SharePhoto] = []
    var photoError: String? = nil
    var files: [File] = []
    var fileError: String? = nil

    var photoSummary: String { String(localized: .AlfonsoShare.sharePhotos(count: photos.count)) }
    var attachmentCount: Int { photos.count + files.count }
    var includesFiles: Bool { !files.isEmpty || fileError != nil }
    var attachmentSummary: String {
        let fileSummary = String(localized: .AlfonsoShare.shareFiles(count: files.count))
        if photos.isEmpty { return fileSummary }
        return files.isEmpty ? photoSummary : String(localized: .AlfonsoShare.sharePhotosAndFiles(photos: photoSummary, files: fileSummary))
    }

    @MainActor
    static func load(from items: [NSExtensionItem], root: URL? = ShareFolder.root()) async -> SharedContent {
        var content = SharedContent()
        var exceededCount = false
        if let root {
            SharePhoto.prune(root: root)
            ShareFile.prune(root: root)
        }
        for item in items {
            let description = (item.attributedContentText?.string ?? item.attributedTitle?.string)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            for provider in item.attachments ?? [] {
                let roomForAttachment = content.attachmentCount < SharePhoto.maximumCount
                if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                    guard roomForAttachment else {
                        exceededCount = true
                        continue
                    }
                    if let root, let photo = await loadPhoto(from: provider, root: root) { content.photos.append(photo) }
                    else { content.photoError = String(localized: .AlfonsoShare.sharePhotoUnreadable) }
                    continue
                }
                switch await loadItem(from: provider, root: root, roomForAttachment: roomForAttachment) {
                case let .link(url):
                    if content.link == nil {
                        content.link = url
                        if let description, !description.isEmpty, description != url.absoluteString {
                            content.title = description
                        }
                    }
                case let .text(text):
                    if content.text == nil { content.text = text }
                case let .photo(photo):
                    if let photo { content.photos.append(photo) }
                    else { content.photoError = String(localized: .AlfonsoShare.sharePhotoUnreadable) }
                case let .file(file):
                    if let file { content.files.append(file) }
                    else { content.fileError = String(localized: .AlfonsoShare.shareFileUnreadable) }
                case .tooManyPhotos:
                    exceededCount = true
                case .tooManyFiles:
                    exceededCount = true
                    content.fileError = String(localized: .AlfonsoShare.shareTooMany)
                case nil:
                    break
                }
            }
        }
        if exceededCount {
            if content.includesFiles { content.fileError = String(localized: .AlfonsoShare.shareTooMany) }
            else { content.photoError = String(localized: .AlfonsoShare.shareTooManyPhotos) }
        }
        // Text that is only a web address is the link itself, shared by an app
        // that offers no link type.
        if content.link == nil, let text = content.text?.trimmingCharacters(in: .whitespacesAndNewlines),
           let url = URL(string: text), url.scheme == "http" || url.scheme == "https", url.host != nil {
            content.link = url
            content.text = nil
        }
        return content
    }

    @MainActor
    private static func loadPhoto(from provider: NSItemProvider, root: URL) async -> SharePhoto? {
        await withCheckedContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { url, _ in
                continuation.resume(returning: url.flatMap { stagePhoto(from: $0, root: root) })
            }
        }
    }

    private static func stagePhoto(from url: URL, root: URL) -> SharePhoto? {
        // ImageIO decodes only a bounded thumbnail, never the original
        // camera bitmap. Re-encoding also removes location and EXIF data.
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 2048,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        let photo = SharePhoto(file: UUID().uuidString + ".jpg")
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let destinationURL = try? photo.url(in: root) else { return nil }
        do {
            try FileManager.default.createDirectory(at: SharePhoto.folder(root), withIntermediateDirectories: true)
            guard let destination = CGImageDestinationCreateWithURL(destinationURL as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
            else { throw CocoaError(.fileWriteUnknown) }
            CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
            guard CGImageDestinationFinalize(destination),
                  (try destinationURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max) <= SharePhoto.maximumBytes
            else { throw CocoaError(.fileWriteUnknown) }
            let handle = try FileHandle(forWritingTo: destinationURL)
            try handle.synchronize()
            try handle.close()
            return photo
        } catch {
            try? FileManager.default.removeItem(at: destinationURL)
            return nil
        }
    }

    private enum Item: Sendable {
        case link(URL), text(String), photo(SharePhoto?), file(File?), tooManyPhotos, tooManyFiles
    }

    @MainActor
    private static func loadItem(from provider: NSItemProvider, root: URL?, roomForAttachment: Bool) async -> Item? {
        let suggestedName = provider.suggestedName
        // A URL or string is a value, not necessarily a file. Inspect those
        // representations first so a plain string isn't converted to a file.
        for type: UTType in [.fileURL, .url, .plainText, .text]
        where type == .text ? provider.registeredTypeIdentifiers.contains(type.identifier)
                           : provider.hasItemConformingToTypeIdentifier(type.identifier) {
            let result: Item? = await withCheckedContinuation { continuation in
                provider.loadItem(forTypeIdentifier: type.identifier, options: nil) { @Sendable value, _ in
                    let url: URL?
                    if let value = value as? URL { url = value }
                    else if type.conforms(to: .url), let bytes = value as? Data {
                        url = URL(dataRepresentation: bytes, relativeTo: nil)
                    } else if type.conforms(to: .url), let string = value as? String {
                        url = URL(string: string)
                    } else { url = nil }
                    if let url, url.isFileURL {
                        continuation.resume(returning: stageItem(from: url, type: type, suggestedName: suggestedName,
                                                                 root: root, roomForAttachment: roomForAttachment))
                    } else if let url, url.scheme == "http" || url.scheme == "https" {
                        continuation.resume(returning: .link(url))
                    } else if type.conforms(to: .text),
                              let text = value as? String ?? (value as? Data).flatMap({ String(data: $0, encoding: .utf8) }) {
                        continuation.resume(returning: .text(text))
                    } else {
                        continuation.resume(returning: nil)
                    }
                }
            }
            if let result { return result }
        }
        var offeredFile = false
        for identifier in provider.registeredTypeIdentifiers {
            let type = UTType(identifier)
            guard type?.conforms(to: .url) != true else { continue }
            offeredFile = true
            let result: Item? = await withCheckedContinuation { continuation in
                provider.loadFileRepresentation(forTypeIdentifier: identifier) { url, _ in
                    continuation.resume(returning: url.map {
                        stageItem(from: $0, type: type, suggestedName: suggestedName, root: root,
                                  roomForAttachment: roomForAttachment)
                    })
                }
            }
            if let result { return result }
        }
        return offeredFile ? .file(nil) : nil
    }

    private static func stageItem(from url: URL, type: UTType?, suggestedName: String?, root: URL?,
                                  roomForAttachment: Bool) -> Item {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let name = suggestedName.flatMap { $0.isEmpty ? nil : $0 } ?? url.lastPathComponent
        let nameType = UTType(filenameExtension: (name as NSString).pathExtension)
        let urlType = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType
        if type?.conforms(to: .image) == true || urlType?.conforms(to: .image) == true || nameType?.conforms(to: .image) == true {
            guard roomForAttachment else { return .tooManyPhotos }
            return .photo(root.flatMap { stagePhoto(from: url, root: $0) })
        }
        guard roomForAttachment else { return .tooManyFiles }
        guard let root else { return .file(nil) }
        let mime = (type?.conforms(to: .url) == true ? nil : type?.preferredMIMEType)
            ?? urlType?.preferredMIMEType ?? nameType?.preferredMIMEType ?? "application/octet-stream"
        do {
            let source = try ShareFile.stage(from: url, name: name, mime: mime, in: root)
            return .file(File(name: name, byteCount: source.byteCount, source: source))
        } catch let refusal as ShareFile.TooLarge {
            return .file(File(name: name, byteCount: refusal.byteCount, source: nil))
        } catch {
            return .file(nil)
        }
    }
}
