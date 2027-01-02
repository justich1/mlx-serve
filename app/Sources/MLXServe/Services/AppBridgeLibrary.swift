import Foundation
import CryptoKit
import Darwin

/// Known generated media, visible attachments and explicitly linked workspace outputs.
enum AppBridgeLibrary {
    static let maxDownload = 64 * 1024 * 1024
    struct Entry: Encodable, Sendable {
        let id: String
        let name: String
        let kind: String
        let size: Int
        let modifiedAt: Date
        let downloadable: Bool
        let folderPath: [String]
        let trashVersion: String?
        fileprivate let url: URL

        enum CodingKeys: String, CodingKey { case id, name, kind, size, modifiedAt, downloadable, folderPath, trashVersion }
    }

    static func catalog(mediaRoots: [String: String], attachmentPaths: [String], attachmentRoot: String) -> [Entry] {
        let fm = FileManager.default
        var entries: [String: Entry] = [:]
        func add(_ url: URL, root: URL, kind: String) {
            if let item = entry(url, root: root, kind: kind, canTrash: kind != "attachment") { entries[item.id] = item }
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

    private static func entry(_ url: URL, root: URL, kind: String, canTrash: Bool = false) -> Entry? {
        let lexicalRoot = root.standardizedFileURL
        let lexicalFile = url.standardizedFileURL
        let resolvedRoot = lexicalRoot.resolvingSymlinksInPath()
        guard lexicalFile.path.hasPrefix(lexicalRoot.path + "/"),
              (try? lexicalRoot.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else { return nil }
        let relative = String(lexicalFile.path.dropFirst(lexicalRoot.path.count + 1))
        let canonical = resolvedRoot.appendingPathComponent(relative).standardizedFileURL
        guard canonical.path.hasPrefix(resolvedRoot.path + "/"),
              canonical.resolvingSymlinksInPath().path == canonical.path,
              let attrs = try? FileManager.default.attributesOfItem(atPath: canonical.path),
              attrs[.type] as? FileAttributeType == .typeRegular,
              let size = (attrs[.size] as? NSNumber)?.intValue else { return nil }
        if kind == "output" {
            guard !relative.split(separator: "/").contains(where: { $0.hasPrefix(".") }),
                  (attrs[.referenceCount] as? NSNumber)?.intValue == 1 else { return nil }
        }
        let id = SHA256.hash(data: Data(canonical.path.utf8)).map { String(format: "%02x", $0) }.joined()
        var info = stat()
        let trashVersion = canTrash && lstat(canonical.path, &info) == 0 &&
            (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG) && info.st_nlink == 1
            ? version(info) : nil
        return Entry(id: id, name: canonical.lastPathComponent, kind: kind, size: size,
                     modifiedAt: attrs[.modificationDate] as? Date ?? .distantPast,
                     downloadable: size <= maxDownload, folderPath: folders(canonical), trashVersion: trashVersion, url: canonical)
    }

    /// Home-relative labels preserve the directory hierarchy without publishing the account name.
    private static func folders(_ file: URL) -> [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path
        let parent = file.deletingLastPathComponent().path
        if parent == home { return ["~"] }
        let inHome = parent.hasPrefix(home + "/")
        let path = inHome ? String(parent.dropFirst(home.count + 1)) : parent
        var parts = path.split(separator: "/").map(String.init)
        if !parts.isEmpty { parts[0] = (inHome ? "~/" : "/") + parts[0] }
        return parts
    }

    /// Recursive listing is a separate, local opt-in. Never use a URL from a web request as a root.
    static func projectCatalog(roots: [String]) -> (entries: [Entry], limited: Bool) {
        let fm = FileManager.default
        var entries: [String: Entry] = [:]
        var visited = 0
        for path in roots {
            guard let approved = projectRoot(NSString(string: path).expandingTildeInPath) else { continue }
            let root = approved.resolvingSymlinksInPath()
            guard let enumerator = fm.enumerator(at: root,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles]) else { continue }
            for case let file as URL in enumerator {
                visited += 1
                if visited > 20_000 || entries.count >= 4_000 { return (Array(entries.values), true) }
                guard let values = try? file.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                      values.isSymbolicLink != true else { enumerator.skipDescendants(); continue }
                if values.isDirectory == true {
                    if file.resolvingSymlinksInPath().path != file.path { enumerator.skipDescendants() }
                    continue
                }
                if let item = entry(file, root: root, kind: "output", canTrash: true) { entries[item.id] = item }
            }
        }
        return (Array(entries.values), false)
    }

    struct Linked: Encodable, Sendable {
        let reference: String
        let file: Entry
    }

    // Only explicit Markdown sandbox links in completed assistant messages are candidates.
    private static let linkPattern = try! NSRegularExpression(
        pattern: #"\[[^\]\r\n]{1,256}\]\(sandbox:(?:<([^>\r\n]{1,4096})>|([^()\r\n]{1,4096}))\)"#)

    static func projectRoot(_ path: String) -> URL? {
        guard path.hasPrefix("/") else { return nil }
        let url = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        let canonical = url.resolvingSymlinksInPath()
        let lexicalPath = url.path
        let expected = ["/var", "/tmp", "/etc"].contains(where: { lexicalPath == $0 || lexicalPath.hasPrefix($0 + "/") })
            ? "/private" + lexicalPath : lexicalPath
        guard canonical.path == expected else { return nil }
        let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path
        let config = home + "/.mlx-serve"
        // A whole home, a parent of home, or the configuration store is not a project.
        guard !["/", "/private", "/private/tmp", "/private/var", "/private/etc", "/Volumes", "/System", "/Library", "/Applications"].contains(canonical.path),
              canonical.path != home, !home.hasPrefix(canonical.path + "/"),
              canonical.path != config, !canonical.path.hasPrefix(config + "/") ||
                canonical.path == config + "/workspace" || canonical.path.hasPrefix(config + "/workspace/"),
              (try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]).isDirectory) == true,
              (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else { return nil }
        return url
    }

    static func linked(in text: String, projectRoots: [String], mediaRoots: [String: String]) -> [Linked] {
        let source = String(text.prefix(262_144))
        guard source.contains("sandbox:") else { return [] }
        let roots = projectRoots.compactMap(projectRoot)
        var links: [Linked] = []
        var seen = Set<String>()
        for match in linkPattern.matches(in: source, range: NSRange(source.startIndex..., in: source)).prefix(32) {
            let group = match.range(at: 1).location != NSNotFound ? 1 : 2
            guard let whole = Range(match.range, in: source),
                  let target = Range(match.range(at: group), in: source),
                  let path = source[target].removingPercentEncoding,
                  path.hasPrefix("/"), !path.contains("\\"),
                  !path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
                  !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else { continue }
            let url = URL(fileURLWithPath: path)
            // App-owned media roots are already part of the ordinary library.
            let media = mediaRoots.compactMap { kind, root -> Entry? in
                let base = URL(fileURLWithPath: root, isDirectory: true)
                let day = url.deletingLastPathComponent()
                guard day.deletingLastPathComponent().standardizedFileURL == base.standardizedFileURL,
                      day.lastPathComponent.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil else { return nil }
                return entry(url, root: base, kind: kind)
            }.first
            let item = media ?? roots.lazy.compactMap { entry(url, root: $0, kind: "output") }.first
            let reference = String(source[whole])
            if let item, seen.insert(reference).inserted { links.append(Linked(reference: reference, file: item)) }
        }
        return links
    }

    // Bind destructive requests to the file identity and version shown to the user.
    private static func version(_ info: stat) -> String {
        let identity = "\(info.st_dev):\(info.st_ino):\(info.st_size):\(info.st_mtimespec.tv_sec):\(info.st_mtimespec.tv_nsec):\(info.st_ctimespec.tv_sec):\(info.st_ctimespec.tv_nsec)"
        return SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    // Traverse directories with descriptors, never following a replaced symlink.
    private static func openDirectory(_ url: URL) -> Int32 {
        var parent = Darwin.open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard parent >= 0 else { return -1 }
        for component in url.pathComponents.dropFirst() {
            let next = Darwin.openat(parent, component, O_RDONLY | O_NOFOLLOW | O_DIRECTORY | O_CLOEXEC)
            Darwin.close(parent)
            guard next >= 0 else { return -1 }
            parent = next
        }
        return parent
    }

    private static func openRegular(_ url: URL) -> Int32 {
        let parent = openDirectory(url.deletingLastPathComponent())
        guard parent >= 0 else { return -1 }
        defer { Darwin.close(parent) }
        return Darwin.openat(parent, url.lastPathComponent, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    }

    /// Move only explicitly shared or generated files to the Mac's Trash. The web
    /// provides an opaque catalog ID/version, never a path or a destination.
    static func trash(id: String, version expected: String, in entries: [Entry],
                      destination: URL? = nil) -> AppBridgeResponse {
        guard let entry = entries.first(where: { $0.id == id }) else { return .init(status: 404, body: Data()) }
        guard let listed = entry.trashVersion else { return .init(status: 403, body: Data()) }
        guard listed == expected else { return .init(status: 409, body: Data()) }
        let parent = openDirectory(entry.url.deletingLastPathComponent())
        guard parent >= 0 else { return .init(status: 409, body: Data()) }
        defer { Darwin.close(parent) }
        let target = destination?.resolvingSymlinksInPath() ??
            FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().appendingPathComponent(".Trash")
        let trash = openDirectory(target)
        guard trash >= 0 else { return .init(status: 500, body: Data()) }
        defer { Darwin.close(trash) }
        var info = stat()
        guard fstatat(parent, entry.name, &info, AT_SYMLINK_NOFOLLOW) == 0,
              (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG), info.st_nlink == 1,
              version(info) == expected else { return .init(status: 409, body: Data()) }
        // Descriptor-relative exclusive rename never overwrites an existing Trash item.
        // On another volume the operation fails safely; no permanent unlink fallback.
        var result = Darwin.renameatx_np(parent, entry.name, trash, entry.name, UInt32(RENAME_EXCL))
        if result != 0 && errno == EEXIST {
            let unique = UUID().uuidString + "-" + entry.name
            result = Darwin.renameatx_np(parent, entry.name, trash, unique, UInt32(RENAME_EXCL))
        }
        guard result == 0 else { return .init(status: 500, body: Data()) }
        return .init(status: 200, body: Data("{\"ok\":true}".utf8))
    }

    static func file(id: String, in entries: [Entry]) -> AppBridgeResponse? {
        guard let entry = entries.first(where: { $0.id == id }) else { return nil }
        guard entry.downloadable else { return .init(status: 413, body: Data()) }
        guard entry.url.resolvingSymlinksInPath().path == entry.url.path else { return nil }
        let fd = openRegular(entry.url)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
              info.st_size >= 0, info.st_size <= maxDownload,
              entry.kind != "output" || info.st_nlink == 1 else { return nil }
        if info.st_size == 0 { return .init(status: 200, body: Data(), contentType: "application/octet-stream") }
        guard let body = try? handle.read(upToCount: maxDownload + 1), body.count <= maxDownload else { return nil }
        return .init(status: 200, body: body, contentType: "application/octet-stream")
    }
}
