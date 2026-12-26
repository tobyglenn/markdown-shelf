import CryptoKit
import Observation
import SwiftUI

struct ShelfItem: Codable, Hashable, Identifiable {
    var id: String
    var name: String
    var folder: String?
    var modified: Date?
    var size: Int?
    var isFolder = false

    init?(_ fields: [String: Any]) {
        guard let id = fields["id"] as? String, let name = fields["name"] as? String else { return nil }
        self.id = id
        self.name = name
        folder = fields["folder"] as? String
        modified = (fields["modified"] as? Double).map(Date.init(timeIntervalSince1970:))
        size = fields["size"] as? Int
        isFolder = fields["dir"] as? Bool ?? false
    }
}

/// Where a document comes from, which is also how its images and links are found.
enum DocumentSource: Hashable, Codable {
    case mac(server: String, id: String, name: String)
    case github(GitHubLocation)

    var name: String {
        switch self {
        case .mac(_, _, let name): return name
        case .github(let location): return (location.path as NSString).lastPathComponent
        }
    }
}

struct FolderPlace: Hashable {
    var server: String
    var item: ShelfItem
}

struct LoadedDocument {
    var text: String
    var isSavedCopy = false
}

@MainActor @Observable final class Library {
    struct Mac: Identifiable {
        enum State { case idle, loading, online, offline, refused }
        var pairing: ShelfPairing
        var recents: [ShelfItem] = []
        var folders: [ShelfItem] = []
        var state = State.idle
        var id: String { pairing.sid }
    }

    private struct Index: Codable {
        var recents: [ShelfItem]
        var folders: [ShelfItem]
    }

    private(set) var macs: [Mac] = []
    private(set) var github: [GitHubLocation] = []
    @ObservationIgnored private var clients: [String: ShelfClient] = [:]
    @ObservationIgnored private let files = SavedFiles()

    init() {
        macs = PairingStore.load().map { pairing in
            let index = files.decode(Index.self, "\(pairing.sid)/index.json")
            return Mac(pairing: pairing, recents: index?.recents ?? [], folders: index?.folders ?? [])
        }
        github = files.decode([GitHubLocation].self, "github.json") ?? []
    }

    private func client(_ server: String) throws -> ShelfClient {
        if let client = clients[server] { return client }
        guard let mac = macs.first(where: { $0.id == server }) else { throw ShelfError.closed }
        let client = ShelfClient(pairing: mac.pairing, deviceName: UIDevice.current.name)
        clients[server] = client
        return client
    }

    // MARK: Macs

    /// Connects before saving, so a mistyped or expired code is never kept.
    func pair(_ pairing: ShelfPairing) async throws {
        let client = ShelfClient(pairing: pairing, deviceName: UIDevice.current.name)
        _ = try await client.request("hello", ["device": UIDevice.current.name])
        await clients[pairing.sid]?.disconnect()
        clients[pairing.sid] = client
        macs.removeAll { $0.id == pairing.sid }
        macs.append(Mac(pairing: pairing))
        PairingStore.save(macs.map(\.pairing))
        await refresh(pairing.sid)
    }

    func forget(_ server: String) {
        if let client = clients.removeValue(forKey: server) { Task { await client.disconnect() } }
        macs.removeAll { $0.id == server }
        PairingStore.save(macs.map(\.pairing))
        files.remove(server)
    }

    func refreshAll() async {
        await withTaskGroup(of: Void.self) { group in
            for mac in macs { group.addTask { await self.refresh(mac.id) } }
        }
    }

    func refresh(_ server: String) async {
        guard let client = try? client(server), update(server, { $0.state = .loading }) else { return }
        do {
            let recents = try await items(client.request("recents"))
            let folders = try await items(client.request("roots"))
            update(server) {
                $0.recents = recents
                $0.folders = folders
                $0.state = .online
            }
            files.encode(Index(recents: recents, folders: folders), "\(server)/index.json")
            await saveCopies(of: recents, server: server, client: client)
        } catch is CancellationError {
            update(server) { $0.state = .idle }
        } catch {
            update(server) { $0.state = .offline }
        }
    }

    @discardableResult private func update(_ server: String, _ change: (inout Mac) -> Void) -> Bool {
        guard let i = macs.firstIndex(where: { $0.id == server }) else { return false }
        change(&macs[i])
        return true
    }

    private func items(_ reply: ShelfMessage) -> [ShelfItem] {
        (reply.header["items"] as? [[String: Any]] ?? []).compactMap(ShelfItem.init)
    }

    func contents(of place: FolderPlace) async throws -> [ShelfItem] {
        try await items(client(place.server).request("list", ["id": place.item.id]))
    }

    /// Keeps recent files readable away from the Mac.
    private func saveCopies(of items: [ShelfItem], server: String, client: ShelfClient) async {
        for item in items where (item.size ?? 0) < 1_000_000 {
            let path = "\(server)/\(SavedFiles.key(item.id)).md"
            if let saved = files.modified(path), let changed = item.modified, saved >= changed { continue }
            guard let reply = try? await client.request("file", ["id": item.id]) else { continue }
            files.write(reply.body, path)
        }
    }

    // MARK: Documents

    private func savedPath(_ source: DocumentSource) -> String {
        switch source {
        case .mac(let server, let id, _): return "\(server)/\(SavedFiles.key(id)).md"
        case .github(let location): return "github/\(SavedFiles.key("\(location)")).md"
        }
    }

    /// The copy on this device, to show while the current version loads.
    func saved(_ source: DocumentSource) -> LoadedDocument? {
        files.read(savedPath(source)).map { LoadedDocument(text: String(decoding: $0, as: UTF8.self)) }
    }

    func load(_ source: DocumentSource) async throws -> LoadedDocument {
        let path = savedPath(source)
        switch source {
        case .mac(let server, let id, _):
            do {
                let reply = try await client(server).request("file", ["id": id])
                files.write(reply.body, path)
                return LoadedDocument(text: String(decoding: reply.body, as: UTF8.self))
            } catch ShelfError.remote(let code) {
                files.remove(path) // No longer shared.
                throw ShelfError.remote(code)
            } catch {
                guard let saved = files.read(path) else { throw error }
                return LoadedDocument(text: String(decoding: saved, as: UTF8.self), isSavedCopy: true)
            }
        case .github(let location):
            do {
                let text = try await GitHubClient.text(of: location)
                files.write(Data(text.utf8), path)
                remember(location)
                return LoadedDocument(text: text)
            } catch let error as URLError {
                guard let saved = files.read(path) else { throw error }
                return LoadedDocument(text: String(decoding: saved, as: UTF8.self), isSavedCopy: true)
            }
        }
    }

    func image(_ path: String, for source: DocumentSource) async throws -> (data: Data, mime: String) {
        switch source {
        case .mac(let server, let id, _):
            let saved = "\(server)/images/\(SavedFiles.key(id + "\n" + path)).\((path as NSString).pathExtension.lowercased())"
            do {
                let reply = try await client(server).request("asset", ["id": id, "path": path])
                files.write(reply.body, saved)
                return (reply.body, reply.header["mime"] as? String ?? "application/octet-stream")
            } catch {
                guard let data = files.read(saved) else { throw error }
                return (data, SavedFiles.mime(saved))
            }
        case .github(let location):
            guard let base = location.rawURL, let encoded = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
                  let url = URL(string: encoded, relativeTo: base) else { throw ShelfError.closed }
            let (data, response) = try await URLSession.shared.data(from: url)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw ShelfError.closed }
            return (data, SavedFiles.mime(path))
        }
    }

    /// Follows a relative link from one document to another.
    func linked(_ path: String, from source: DocumentSource) async throws -> DocumentSource {
        switch source {
        case .mac(let server, let id, _):
            let reply = try await client(server).request("link", ["id": id, "path": path])
            guard let target = reply.header["id"] as? String, let name = reply.header["name"] as? String
            else { throw ShelfError.badFrame }
            return .mac(server: server, id: target, name: name)
        case .github(let location):
            let folder = URL(fileURLWithPath: "/" + location.path).deletingLastPathComponent()
            let target = path.hasPrefix("/") ? URL(fileURLWithPath: path) : folder.appendingPathComponent(path)
            return .github(location.file(String(target.standardized.path.dropFirst()), ref: location.ref ?? "HEAD"))
        }
    }

    private func remember(_ location: GitHubLocation) {
        github.removeAll { $0 == location }
        github.insert(location, at: 0)
        github = Array(github.prefix(30))
        files.encode(github, "github.json")
    }

    func forget(_ location: GitHubLocation) {
        github.removeAll { $0 == location }
        files.encode(github, "github.json")
        files.remove("github/\(SavedFiles.key("\(location)")).md")
    }
}

/// Copies kept on the phone, encrypted by iOS until first unlock and left out of backups.
struct SavedFiles {
    private let root: URL

    init() {
        var folder = URL.applicationSupportDirectory.appending(path: "Shelf", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        root = folder
    }

    static func key(_ text: String) -> String { Data(SHA256.hash(data: Data(text.utf8)).prefix(16)).shelfHex }

    static func mime(_ path: String) -> String {
        switch (path as NSString).pathExtension.lowercased() {
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "svg": return "image/svg+xml"
        case "heic": return "image/heic"
        case "bmp": return "image/bmp"
        default: return "application/octet-stream"
        }
    }

    func read(_ path: String) -> Data? { try? Data(contentsOf: root.appending(path: path)) }

    func write(_ data: Data, _ path: String) {
        let url = root.appending(path: path)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func modified(_ path: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: root.appending(path: path).path))?[.modificationDate] as? Date
    }

    func remove(_ path: String) { try? FileManager.default.removeItem(at: root.appending(path: path)) }

    func decode<T: Decodable>(_ type: T.Type, _ path: String) -> T? {
        read(path).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }

    func encode<T: Encodable>(_ value: T, _ path: String) {
        if let data = try? JSONEncoder().encode(value) { write(data, path) }
    }
}

/// Pairing secrets, kept in the keychain of this device only.
enum PairingStore {
    private static let query: [CFString: Any] = [
        kSecClass: kSecClassGenericPassword, kSecAttrService: "shelf.pairings", kSecAttrAccount: "macs",
    ]

    static func load() -> [ShelfPairing] {
        var result: CFTypeRef?
        SecItemCopyMatching(query.merging([kSecReturnData: true]) { a, _ in a } as CFDictionary, &result)
        return (result as? Data).flatMap { try? JSONDecoder().decode([ShelfPairing].self, from: $0) } ?? []
    }

    static func save(_ pairings: [ShelfPairing]) {
        SecItemDelete(query as CFDictionary)
        guard !pairings.isEmpty, let data = try? JSONEncoder().encode(pairings) else { return }
        SecItemAdd(query.merging([
            kSecValueData: data, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]) { a, _ in a } as CFDictionary, nil)
    }
}

extension Error {
    /// What went wrong and what to do about it.
    var shelfMessage: String {
        switch self as? ShelfError {
        case .remote("denied")?, .remote("unknown")?: return "Your Mac isn’t sharing this file any more. Open it on the Mac to share it again."
        case .remote("too-large")?: return "This file is too large to open on your phone."
        case .remote?: return "Your Mac couldn’t read this file."
        case .badPairingCode?: return "That isn’t a pairing code. On your Mac, choose File > Read on Your Phone."
        case .some: return "Can’t reach your Mac. Check that the app is open there and that both are on the same network."
        case nil: return localizedDescription
        }
    }
}
