import Foundation
import CryptoKit
import Darwin

/// Only known generated media and visible chat attachments, not arbitrary paths.
enum AppBridgeLibrary {
    static let maxDownload = 64 * 1024 * 1024
    struct Entry: Encodable {
        let id: String
        let name: String
        let kind: String
        let size: Int
        let modifiedAt: Date
        let downloadable: Bool
        fileprivate let url: URL

        enum CodingKeys: String, CodingKey { case id, name, kind, size, modifiedAt, downloadable }
    }

    static func catalog(mediaRoots: [String: String], attachmentPaths: [String], attachmentRoot: String) -> [Entry] {
        let fm = FileManager.default
        var entries: [String: Entry] = [:]
        func add(_ url: URL, root: URL, kind: String) {
            let lexicalRoot = root.standardizedFileURL
            let lexicalFile = url.standardizedFileURL
            let resolvedRoot = lexicalRoot.resolvingSymlinksInPath()
            guard lexicalFile.path.hasPrefix(lexicalRoot.path + "/"),
                  (try? lexicalRoot.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else { return }
            let relative = String(lexicalFile.path.dropFirst(lexicalRoot.path.count + 1))
            let canonical = resolvedRoot.appendingPathComponent(relative).standardizedFileURL
            guard canonical.path.hasPrefix(resolvedRoot.path + "/"),
                  canonical.resolvingSymlinksInPath().path == canonical.path,
                  let attrs = try? fm.attributesOfItem(atPath: canonical.path),
                  attrs[.type] as? FileAttributeType == .typeRegular,
                  let size = (attrs[.size] as? NSNumber)?.intValue else { return }
            let id = SHA256.hash(data: Data(canonical.path.utf8)).map { String(format: "%02x", $0) }.joined()
            entries[id] = Entry(id: id, name: canonical.lastPathComponent, kind: kind, size: size,
                                modifiedAt: attrs[.modificationDate] as? Date ?? .distantPast,
                                downloadable: size <= maxDownload, url: canonical)
        }
        for (kind, path) in mediaRoots {
            let root = URL(fileURLWithPath: path, isDirectory: true)
            let days = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles])) ?? []
            for day in days where day.lastPathComponent.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil {
                guard let values = try? day.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]), values.isDirectory == true, values.isSymbolicLink != true else { continue }
                let files = (try? fm.contentsOfDirectory(at: day, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
                for file in files { add(file, root: root, kind: kind) }
            }
        }
        let root = URL(fileURLWithPath: attachmentRoot, isDirectory: true)
        for path in attachmentPaths { add(URL(fileURLWithPath: path), root: root, kind: "attachment") }
        return entries.values.sorted { $0.modifiedAt > $1.modifiedAt }
    }

    static func file(id: String, in entries: [Entry]) -> AppBridgeResponse? {
        guard let entry = entries.first(where: { $0.id == id }) else { return nil }
        guard entry.downloadable else { return .init(status: 413, body: Data()) }
        guard entry.url.resolvingSymlinksInPath().path == entry.url.path else { return nil }
        let fd = Darwin.open(entry.url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
              info.st_size >= 0, info.st_size <= maxDownload else { return nil }
        if info.st_size == 0 { return .init(status: 200, body: Data(), contentType: "application/octet-stream") }
        guard let body = try? handle.read(upToCount: maxDownload + 1), body.count <= maxDownload else { return nil }
        return .init(status: 200, body: body, contentType: "application/octet-stream")
    }
}
