import QuickLookThumbnailing
import UIKit

/// First-page previews of documents (PDF, Office, text…). The server only makes previews of images,
/// so small documents are downloaded and drawn by QuickLook. Cached on disk.
enum DocumentThumbnails {
    /// `ImageLoader` treats this scheme as "the first page of file <host>".
    static let scheme = "quarkmost-document"
    /// Bigger documents show their type icon: too much to download just for a preview.
    static let maxSize: Int64 = 5 << 20

    static func thumbnailURL(_ file: FileInfo) -> URL? {
        let types: Set = ["pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages", "numbers", "key",
                          "rtf", "txt", "md", "csv", "log", "json", "html", "xml", "swift", "py", "js", "sh"]
        let ext = file.extension.lowercased()
        guard file.size <= maxSize, types.contains(ext) else { return nil }
        return URL(string: "\(scheme)://\(file.id)/\(ext)")
    }

    private static let directory: URL = {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("document-thumbs")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    static func thumbnail(fileId: String, fileExtension: String, load: (URL) async -> Data?) async -> UIImage? {
        let jpg = directory.appendingPathComponent("\(fileId).jpg")
        if let data = try? Data(contentsOf: jpg), let image = UIImage(data: data) { return image }
        guard let data = await load(ImageLoader.fileURL(fileId: fileId)) else { return nil }
        // QuickLook goes by the file's extension.
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).\(fileExtension)")
        guard (try? data.write(to: file)) != nil else { return nil }
        defer { try? FileManager.default.removeItem(at: file) }
        let request = QLThumbnailGenerator.Request(fileAt: file, size: CGSize(width: 400, height: 520), scale: 2,
                                                   representationTypes: .thumbnail)
        guard let image = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).uiImage else { return nil }
        try? image.jpegData(compressionQuality: 0.8)?.write(to: jpg)
        return image
    }
}
