import Foundation
import AppKit
import PDFKit
import ImageIO

/// A web attachment is carried only by an authenticated turn. The client never
/// chooses a destination path, and abandoned composer files are not written.
struct AppBridgeAttachment: Decodable {
    let name: String
    let data: Data
    static let maxBytes = 8 * 1024 * 1024

    enum Invalid: Error { case file, limit }
    struct Prepared {
        let preamble: String
        let images: [PendingImage]
    }

    static func prepare(_ files: [Self]) throws -> Prepared {
        guard files.count <= 8, files.reduce(0, { $0 + $1.data.count }) <= maxBytes else { throw Invalid.limit }
        var docs: [PendingTextDoc] = []
        var images: [PendingImage] = []
        var textBytes = 0
        for file in files {
            guard !file.name.isEmpty, file.name.utf8.count <= 255, file.name != ".", file.name != "..",
                  !file.name.contains("/"), !file.name.contains("\\"),
                  !file.name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
                  !file.data.isEmpty else { throw Invalid.file }
            let ext = (file.name as NSString).pathExtension.lowercased()
            if ext == "pdf" {
                guard let pdf = PDFDocument(data: file.data), !pdf.isLocked else { throw Invalid.file }
                guard pdf.pageCount <= 500 else { throw Invalid.limit }
                var pages: [String] = []
                for i in 0..<pdf.pageCount {
                    let page = pdf.page(at: i)?.string ?? ""
                    textBytes += page.utf8.count + 1
                    guard textBytes <= TextAttachment.maxBytes else { throw Invalid.limit }
                    pages.append(page)
                }
                let text = pages.joined(separator: "\n")
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Invalid.file }
                docs.append(.init(name: file.name, text: text, kind: .pdf))
            } else if TextAttachment.isTextFile(ext: ext) {
                guard let text = TextAttachment.decode(file.data) else { throw Invalid.file }
                textBytes += text.utf8.count
                docs.append(.init(name: file.name, text: text, kind: .text))
            } else {
                // Refuse oversized decoded images before invoking AppKit's decoder.
                guard let source = CGImageSourceCreateWithData(file.data as CFData, nil),
                      let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                      let width = props[kCGImagePropertyPixelWidth] as? NSNumber,
                      let height = props[kCGImagePropertyPixelHeight] as? NSNumber,
                      width.doubleValue > 0, height.doubleValue > 0,
                      width.doubleValue * height.doubleValue <= 40_000_000,
                      let image = NSImage(data: file.data) else { throw Invalid.file }
                images.append(.init(image: image, original: file.data, filename: file.name))
            }
            guard textBytes <= TextAttachment.maxBytes else { throw Invalid.limit }
        }
        return Prepared(preamble: PendingTextDoc.preamble(docs), images: images)
    }

    /// The same native image storage used by the desktop composer.
    static func storeImages(_ pending: [PendingImage]) throws -> [ChatImage]? {
        var images: [ChatImage] = []
        do {
            for item in pending {
                var image = ChatImage(data: Data())
                guard let payload = AttachmentStore.payload(for: item, id: image.id),
                      let path = AttachmentStore.write(payload.data, named: payload.name) else { throw Invalid.file }
                image.data = payload.data
                image.path = path
                images.append(image)
            }
        } catch {
            for image in images { if let path = image.path { try? FileManager.default.removeItem(atPath: path) } }
            throw error
        }
        return images.isEmpty ? nil : images
    }
}
