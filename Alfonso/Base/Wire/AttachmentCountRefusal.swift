/// The server's count refusal describes the allowance the model actually enforced.
package struct AttachmentCountRefusal: Equatable, Sendable {
    package let maxImages: Int
    package let maxFiles: Int
    package let images: Int
    package let files: Int

    package static func decode(_ raw: Any?) -> AttachmentCountRefusal? {
        guard let object = raw as? [String: Any],
              let maxImages = object["maxImages"] as? Int, maxImages >= 0,
              let maxFiles = object["maxFiles"] as? Int, maxFiles >= 0,
              let images = object["images"] as? Int, let files = object["files"] as? Int else { return nil }
        return AttachmentCountRefusal(maxImages: maxImages, maxFiles: maxFiles, images: images, files: files)
    }

    package init(maxImages: Int, maxFiles: Int, images: Int, files: Int) {
        self.maxImages = maxImages
        self.maxFiles = maxFiles
        self.images = images
        self.files = files
    }
}
