import CryptoKit
import Foundation

/// Decides what a paired phone may read and answers its requests. Read only.
/// Kept free of AppKit and networking so it can be tested directly.
final class ShelfLibrary {
    static let documentTypes: Set<String> = ["md", "markdown", "mdown", "mkd", "txt"]
    static let imageTypes = ["png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif",
                             "webp": "image/webp", "svg": "image/svg+xml", "bmp": "image/bmp", "heic": "image/heic"]
    static let maxDocument = 10 * 1024 * 1024
    static let maxImage = 15 * 1024 * 1024

    private let idKey: SymmetricKey
    private let name: String
    private let recents: () -> [URL]
    private let roots: () -> [URL]
    /// Items already listed to a phone. An ID is a keyed hash, so it reveals no path.
    private var known: [String: URL] = [:]

    init(name: String, idKey: Data, recents: @escaping () -> [URL], roots: @escaping () -> [URL]) {
        self.name = name
        self.idKey = SymmetricKey(data: idKey)
        self.recents = recents
        self.roots = roots
    }

    private func identify(_ url: URL) -> String {
        let code = HMAC<SHA256>.authenticationCode(for: Data(url.path.utf8), using: idKey)
        let id = Data(code.prefix(16)).shelfBase64URL
        known[id] = url
        return id
    }

    func respond(to request: ShelfMessage) -> ShelfMessage {
        do {
            switch request.header["op"] as? String {
            case "hello": return ShelfMessage(header: ["ok": true, "name": name])
            case "recents": return items(recents().compactMap { describe($0, folder: true) })
            case "roots": return items(roots().map { ["id": identify($0), "name": $0.lastPathComponent] })
            case "list": return items(try list(try item(request)))
            case "file": return try file(try item(request))
            case "asset": return try asset(try item(request), try path(request))
            case "link": return try link(try item(request), try path(request))
            default: throw ShelfError.remote("bad-request")
            }
        } catch ShelfError.remote(let code) {
            return ShelfMessage(header: ["ok": false, "error": code])
        } catch {
            return ShelfMessage(header: ["ok": false, "error": "unreadable"])
        }
    }

    private func items(_ items: [[String: Any]]) -> ShelfMessage {
        ShelfMessage(header: ["ok": true, "items": items])
    }

    private func item(_ request: ShelfMessage) throws -> URL {
        guard let id = request.header["id"] as? String else { throw ShelfError.remote("bad-request") }
        if known[id] == nil {   // The Mac app was relaunched since the phone last listed files.
            (recents() + roots()).forEach { _ = identify($0) }
        }
        guard let url = known[id] else { throw ShelfError.remote("unknown") }
        return url
    }

    private func path(_ request: ShelfMessage) throws -> String {
        guard let path = request.header["path"] as? String, !path.isEmpty, path.utf8.count < 4096,
              !path.hasPrefix("/"), !path.contains("\0") else { throw ShelfError.remote("bad-request") }
        return path
    }

    // MARK: Access rules

    private static func resolve(_ url: URL) -> URL { url.standardizedFileURL.resolvingSymlinksInPath() }

    private static func contains(_ folder: URL, _ url: URL) -> Bool {
        let root = resolve(folder).path
        let prefix = root == "/" ? "/" : root + "/"
        let target = resolve(url).path
        guard target.hasPrefix(prefix) else { return false }
        // Links, images and symlinks must respect the same exclusions as browsing.
        return !target.dropFirst(prefix.count).split(separator: "/").contains {
            $0.hasPrefix(".") || $0 == "node_modules"
        }
    }

    private func root(of url: URL) -> URL? { roots().first { Self.contains($0, url) } }

    private func checkDocument(_ url: URL) throws {
        if recents().contains(where: { $0.path == url.path }) { return }
        guard Self.documentTypes.contains(Self.resolve(url).pathExtension.lowercased()), root(of: url) != nil
        else { throw ShelfError.remote("denied") }
    }

    // MARK: Operations

    private func describe(_ url: URL, folder: Bool = false) -> [String: Any]? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let values = try? URL(fileURLWithPath: url.path)
            .resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey, .isDirectoryKey]) else { return nil }
        // Readers compare these values to decide when an open document needs refreshing.
        // Preserve fractions so consecutive saves in the same second remain distinguishable.
        var item: [String: Any] = [
            "id": identify(url), "name": url.lastPathComponent,
            "modified": values.contentModificationDate?.timeIntervalSince1970 ?? 0, "size": values.fileSize ?? 0,
        ]
        if folder {
            guard values.isDirectory != true else { return nil }
            item["folder"] = url.deletingLastPathComponent().lastPathComponent
        } else {
            item["dir"] = values.isDirectory == true
        }
        return item
    }

    private func list(_ folder: URL) throws -> [[String: Any]] {
        let allowed = roots()
        guard let root = allowed.first(where: { $0.path == folder.path }) ?? allowed.first(where: { Self.contains($0, folder) })
        else { throw ShelfError.remote("denied") }
        let children = try FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles, .skipsPackageDescendants])
        return children.filter { child in
            let resolved = Self.resolve(child)
            guard Self.contains(root, resolved),
                  let values = try? resolved.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isPackageKey])
            else { return false }
            if values.isDirectory == true { return values.isPackage != true && child.lastPathComponent != "node_modules" }
            return values.isRegularFile == true && Self.documentTypes.contains(child.pathExtension.lowercased())
                && Self.documentTypes.contains(resolved.pathExtension.lowercased())
        }.compactMap { describe($0) }.sorted {
            let a = $0["dir"] as? Bool ?? false, b = $1["dir"] as? Bool ?? false
            if a != b { return a }
            return ($0["name"] as? String ?? "").localizedStandardCompare($1["name"] as? String ?? "") == .orderedAscending
        }
    }

    private func read(_ url: URL, limit: Int) throws -> (data: Data, modified: TimeInterval) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let file = URL(fileURLWithPath: Self.resolve(url).path)
        let values = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .contentModificationDateKey])
        guard values.isRegularFile == true else { throw ShelfError.remote("unreadable") }
        guard (values.fileSize ?? 0) <= limit else { throw ShelfError.remote("too-large") }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var data = Data()
        while let chunk = try handle.read(upToCount: min(256 * 1024, limit - data.count + 1)), !chunk.isEmpty {
            guard data.count + chunk.count <= limit else { throw ShelfError.remote("too-large") }
            data.append(chunk)
        }
        return (data, values.contentModificationDate?.timeIntervalSince1970 ?? 0)
    }

    private func file(_ url: URL) throws -> ShelfMessage {
        try checkDocument(url)
        let (data, modified) = try read(url, limit: Self.maxDocument)
        guard String(data: data, encoding: .utf8) != nil else { throw ShelfError.remote("unreadable") }
        return ShelfMessage(header: ["ok": true, "id": identify(url), "name": url.lastPathComponent,
                                     "modified": modified], body: data)
    }

    /// A file the document refers to, confined to its own folder or its project folder.
    private func neighbour(_ path: String, of document: URL) throws -> URL {
        try checkDocument(document)
        let folder = document.deletingLastPathComponent()
        let target = folder.appendingPathComponent(path).standardizedFileURL
        guard Self.contains(root(of: document) ?? folder, target) || Self.contains(folder, target)
        else { throw ShelfError.remote("denied") }
        return target
    }

    private func asset(_ document: URL, _ path: String) throws -> ShelfMessage {
        let target = try neighbour(path, of: document)
        guard let mime = Self.imageTypes[Self.resolve(target).pathExtension.lowercased()] else { throw ShelfError.remote("denied") }
        return ShelfMessage(header: ["ok": true, "mime": mime], body: try read(target, limit: Self.maxImage).data)
    }

    private func link(_ document: URL, _ path: String) throws -> ShelfMessage {
        let target = try neighbour(path, of: document)
        try checkDocument(target)
        guard FileManager.default.fileExists(atPath: target.path) else { throw ShelfError.remote("unknown") }
        return ShelfMessage(header: ["ok": true, "id": identify(target), "name": target.lastPathComponent])
    }
}
