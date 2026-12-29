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

struct FolderListing {
    let items: [ShelfItem]
    var isSavedCopy = false
}

@MainActor @Observable final class Library {
    struct Mac: Identifiable {
        enum State { case idle, loading, online, offline, refused }
        var pairing: ShelfPairing
        var recents: [ShelfItem] = []
        var folders: [ShelfItem] = []
        var state = State.idle
        /// Goes up each time the Mac is reached again, when open documents may be out of date.
        var visits = 0
        var id: String { pairing.sid }
    }

    private struct Index: Codable {
        var recents: [ShelfItem]
        var folders: [ShelfItem]
    }

    private(set) var macs: [Mac] = []
    private(set) var github: [GitHubLocation] = []
    /// Goes up after every successful check, so an open folder knows when to look again.
    private(set) var checks = 0
    private(set) var pairingProblem: String?
    @ObservationIgnored private var clients: [String: any ShelfConnection] = [:]
    @ObservationIgnored private var pendingPairings: [String: UUID] = [:]
    @ObservationIgnored private var githubRemovals: [GitHubLocation: Int] = [:]
    @ObservationIgnored private let files: SavedFiles
    @ObservationIgnored private let pairings: PairingStore
    @ObservationIgnored private let makeClient: @MainActor (ShelfPairing) -> any ShelfConnection
    @ObservationIgnored private let gitHubText: (GitHubLocation) async throws -> String

    init(files: SavedFiles = SavedFiles(), pairings: PairingStore = PairingStore(),
         gitHubText: @escaping (GitHubLocation) async throws -> String = { try await GitHubClient.text(of: $0) },
         makeClient: @escaping @MainActor (ShelfPairing) -> any ShelfConnection = {
             ShelfClient(pairing: $0, deviceName: UIDevice.current.name)
         }) {
        self.files = files
        self.pairings = pairings
        self.makeClient = makeClient
        self.gitHubText = gitHubText
        restorePairings()
        github = files.decode([GitHubLocation].self, "github.json") ?? []
    }

    /// Never replace an unreadable keychain entry with a fresh, empty library.
    func restorePairings() {
        do {
            macs = try pairings.load().map { pairing in
                let index = files.decode(Index.self, "\(pairing.sid)/index.json")
                return Mac(pairing: pairing, recents: index?.recents ?? [], folders: index?.folders ?? [])
            }
            pairingProblem = nil
        } catch { pairingProblem = error.localizedDescription }
    }

    private func client(_ server: String) throws -> any ShelfConnection {
        if let client = clients[server] { return client }
        guard let mac = macs.first(where: { $0.id == server }) else { throw ShelfError.closed }
        let client = makeClient(mac.pairing)
        clients[server] = client
        return client
    }

    /// The user can forget a Mac or pair it again while any request is suspended.
    /// Check after errors too, before touching a replacement pairing's saved copies.
    private func checkCurrent(_ client: any ShelfConnection, _ server: String) throws {
        guard !Task.isCancelled, clients[server] === client else { throw CancellationError() }
    }

    // MARK: Macs

    /// Connects before saving, so a mistyped or expired code is never kept.
    func pair(_ pairing: ShelfPairing) async throws {
        guard pairingProblem == nil else { throw PairingStore.Failure() }
        try Task.checkCancellation()
        let token = UUID()
        pendingPairings[pairing.sid] = token
        defer { if pendingPairings[pairing.sid] == token { pendingPairings[pairing.sid] = nil } }
        let client = makeClient(pairing)
        do {
            _ = try await client.request("hello", ["device": UIDevice.current.name])
            try Task.checkCancellation()
            guard pendingPairings[pairing.sid] == token else { throw CancellationError() }
            let updated = macs.filter { $0.id != pairing.sid } + [Mac(pairing: pairing)]
            try pairings.save(updated.map(\.pairing))
            if let previous = clients.updateValue(client, forKey: pairing.sid) {
                Task { await previous.invalidate() }
            }
            macs = updated // HomeView starts watching immediately, without blocking pairing on downloads.
        } catch {
            await client.invalidate()
            throw error
        }
    }

    func forget(_ server: String) throws {
        pendingPairings[server] = nil
        guard macs.contains(where: { $0.id == server }) else { return }
        let remaining = macs.filter { $0.id != server }
        try files.delete(server)
        try pairings.save(remaining.map(\.pairing))
        if let client = clients.removeValue(forKey: server) { Task { await client.invalidate() } }
        macs = remaining
    }

    func refreshAll() async {
        await withTaskGroup(of: Void.self) { group in
            for mac in macs { group.addTask { await self.refresh(mac.id) } }
        }
    }

    /// Looks for new files until cancelled, which is for as long as the app is on screen.
    func watch() async {
        await withTaskGroup(of: Void.self) { group in
            for mac in macs { group.addTask { await self.watch(mac.id) } }
        }
    }

    private func watch(_ server: String) async {
        if macs.first(where: { $0.id == server })?.state != .idle { await clients[server]?.restart() }
        var arriving = true
        var pause = 0.5
        while !Task.isCancelled && macs.contains(where: { $0.id == server }) {
            // Wi-Fi is often not back yet right after unlocking, so the first tries come quickly.
            if await refresh(server, quietly: true, arriving: arriving) {
                arriving = false
                pause = 5
            } else { pause = min(pause * 2, 5) }
            try? await Task.sleep(for: .seconds(pause))
        }
    }

    /// Changes when an open document may have changed on its Mac.
    func stamp(_ source: DocumentSource) -> [Double]? {
        guard case .mac(let server, let id, _) = source, let mac = macs.first(where: { $0.id == server }) else { return nil }
        return [Double(mac.visits), mac.recents.first { $0.id == id }?.modified?.timeIntervalSince1970 ?? 0,
                mac.state == .offline ? 1 : 0]
    }

    /// Returns whether the Mac answered.
    @discardableResult func refresh(_ server: String, quietly: Bool = false, arriving: Bool = true) async -> Bool {
        guard let client = try? client(server), let before = macs.first(where: { $0.id == server }) else { return false }
        if !quietly { update(server) { $0.state = .loading } }
        if before.state == .offline { await client.restart() }
        do {
            let recents = try await items(client.request("recents", [:]))
            try checkCurrent(client, server)
            let folders = try await items(client.request("roots", [:]))
            try checkCurrent(client, server)
            let returned = arriving || before.state != .online
            let changed = recents != before.recents || folders != before.folders
            checks += 1
            guard returned || changed else { return true }
            update(server) {
                $0.recents = recents
                $0.folders = folders
                $0.state = .online
                if returned { $0.visits += 1 }
            }
            files.encode(Index(recents: recents, folders: folders), "\(server)/index.json")
            await saveCopies(of: recents, server: server, client: client)
            return true
        } catch {
            guard clients[server] === client else { return false }
            // The app left the screen, so this says nothing about the Mac.
            let stopped = Task.isCancelled || error is CancellationError
            if !stopped || !quietly { update(server) { $0.state = stopped ? .idle : .offline } }
            return false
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

    func contents(of place: FolderPlace) async throws -> FolderListing {
        let client = try client(place.server)
        let path = "\(place.server)/folders/\(SavedFiles.key(place.item.id)).json"
        do {
            let listing = try await items(client.request("list", ["id": place.item.id]))
            try checkCurrent(client, place.server)
            if files.decode([ShelfItem].self, path) != listing { files.encode(listing, path) }
            return FolderListing(items: listing)
        } catch {
            try checkCurrent(client, place.server)
            if case ShelfError.remote = error { files.remove(path); throw error }
            guard let saved = files.decode([ShelfItem].self, path) else { throw error }
            return FolderListing(items: saved, isSavedCopy: true)
        }
    }

    /// Keeps recent files readable away from the Mac.
    private func saveCopies(of items: [ShelfItem], server: String, client: any ShelfConnection) async {
        for item in items where (item.size ?? 0) < 1_000_000 {
            guard !Task.isCancelled, clients[server] === client else { return }
            let path = "\(server)/\(SavedFiles.key(item.id)).md"
            // The file system rounds fractional seconds, so an unchanged date can read back slightly off.
            if let changed = item.modified, let saved = files.modified(path),
               abs(saved.timeIntervalSince(changed)) < 0.001 { continue }
            guard let reply = try? await client.request("file", ["id": item.id]) else { continue }
            guard !Task.isCancelled, clients[server] === client else { return }
            files.write(reply.body, path, modified: item.modified)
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
        if case .mac(let server, _, _) = source, !macs.contains(where: { $0.id == server }) { return nil }
        return files.read(savedPath(source)).map { LoadedDocument(text: String(decoding: $0, as: UTF8.self), isSavedCopy: true) }
    }

    func load(_ source: DocumentSource) async throws -> LoadedDocument {
        let path = savedPath(source)
        switch source {
        case .mac(let server, let id, _):
            let client = try client(server)
            do {
                let reply = try await client.request("file", ["id": id])
                try checkCurrent(client, server)
                let modified = (reply.header["modified"] as? Double).map(Date.init(timeIntervalSince1970:))
                files.write(reply.body, path, modified: modified)
                return LoadedDocument(text: String(decoding: reply.body, as: UTF8.self))
            } catch {
                try checkCurrent(client, server)
                if case ShelfError.remote = error { files.remove(path); throw error }
                guard let copy = saved(source) else { throw error }
                return copy
            }
        case .github(let location):
            let removed = githubRemovals[location]
            do {
                let text = try await gitHubText(location)
                try Task.checkCancellation()
                guard removed == githubRemovals[location] else { throw CancellationError() }
                files.write(Data(text.utf8), path)
                remember(location)
                return LoadedDocument(text: text)
            } catch where error is URLError || (error as? GitHubError)?.isTemporary == true {
                try Task.checkCancellation()
                guard removed == githubRemovals[location], let copy = saved(source) else { throw error }
                return copy
            }
        }
    }

    func image(_ path: String, for source: DocumentSource) async throws -> (data: Data, mime: String) {
        switch source {
        case .mac(let server, let id, _):
            let client = try client(server)
            let saved = "\(server)/images/\(SavedFiles.key(id + "\n" + path)).\((path as NSString).pathExtension.lowercased())"
            do {
                let reply = try await client.request("asset", ["id": id, "path": path])
                try checkCurrent(client, server)
                files.write(reply.body, saved)
                let reported = reply.header["mime"] as? String
                return (reply.body, reported.flatMap { SavedFiles.isImage($0) ? $0 : nil } ?? SavedFiles.mime(path))
            } catch {
                try checkCurrent(client, server)
                if case ShelfError.remote = error { files.remove(saved); throw error }
                guard let data = files.read(saved) else { throw error }
                return (data, SavedFiles.mime(saved))
            }
        case .github(let location):
            let target = location.file(location.resolve(path), ref: location.ref ?? "HEAD")
            let data = try await GitHubClient.get(target.rawURL)
            return (data, SavedFiles.mime(path))
        }
    }

    /// Follows a relative link from one document to another.
    func linked(_ path: String, from source: DocumentSource) async throws -> DocumentSource {
        switch source {
        case .mac(let server, let id, _):
            let client = try client(server)
            let reply = try await client.request("link", ["id": id, "path": path])
            try checkCurrent(client, server)
            guard let target = reply.header["id"] as? String, let name = reply.header["name"] as? String
            else { throw ShelfError.badFrame }
            return .mac(server: server, id: target, name: name)
        case .github(let location):
            return .github(location.file(location.resolve(path), ref: location.ref ?? "HEAD"))
        }
    }

    private func remember(_ location: GitHubLocation) {
        github.removeAll { $0 == location }
        github.insert(location, at: 0)
        while github.count > 30 { files.remove(savedPath(.github(github.removeLast()))) }
        files.encode(github, "github.json")
    }

    func forget(_ location: GitHubLocation) {
        githubRemovals[location, default: 0] += 1
        github.removeAll { $0 == location }
        files.encode(github, "github.json")
        files.remove(savedPath(.github(location)))
    }
}

/// Copies kept on the phone, encrypted by iOS until first unlock and left out of backups.
struct SavedFiles {
    private let root: URL

    init(in directory: URL = .applicationSupportDirectory) {
        var folder = directory.appending(path: "Shelf", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        root = folder
    }

    static func key(_ text: String) -> String { Data(SHA256.hash(data: Data(text.utf8)).prefix(16)).shelfHex }

    private static let images = [
        "png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif", "webp": "image/webp",
        "svg": "image/svg+xml", "heic": "image/heic", "bmp": "image/bmp", "avif": "image/avif",
    ]

    static func isImage(_ mime: String) -> Bool { images.values.contains(mime) }
    static func mime(_ path: String) -> String { images[(path as NSString).pathExtension.lowercased()] ?? "application/octet-stream" }

    func read(_ path: String) -> Data? { try? Data(contentsOf: root.appending(path: path)) }

    func write(_ data: Data, _ path: String, modified: Date? = nil) {
        let url = root.appending(path: path)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        do {
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            // Compare Mac revisions to each other. The devices' wall clocks can differ.
            if let modified { try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path) }
        } catch { /* A cache failure must not prevent reading the live document. */ }
    }

    func modified(_ path: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: root.appending(path: path).path))?[.modificationDate] as? Date
    }

    func remove(_ path: String) { try? delete(path) }

    func delete(_ path: String) throws {
        do { try FileManager.default.removeItem(at: root.appending(path: path)) }
        catch CocoaError.fileNoSuchFile { }
    }

    func decode<T: Decodable>(_ type: T.Type, _ path: String) -> T? {
        read(path).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }

    func encode<T: Encodable>(_ value: T, _ path: String) {
        if let data = try? JSONEncoder().encode(value) { write(data, path) }
    }
}

/// Pairing secrets, kept in the keychain of this device only.
struct PairingStore {
    struct Failure: LocalizedError {
        var errorDescription: String? { "Can’t access saved pairings. Unlock this device and try again." }
    }

    var account = "macs"

    private var query: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "shelf.pairings", kSecAttrAccount: account]
    }

    func load() throws -> [ShelfPairing] {
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query.merging([kSecReturnData: true]) { a, _ in a } as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let data = result as? Data,
              let pairings = try? JSONDecoder().decode([ShelfPairing].self, from: data) else { throw Failure() }
        return pairings
    }

    func save(_ pairings: [ShelfPairing]) throws {
        if pairings.isEmpty {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure() }
            return
        }
        let attributes: [CFString: Any] = [
            kSecValueData: try JSONEncoder().encode(pairings),
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        // Update in place so a failed write cannot delete every existing pairing.
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(attributes) { a, _ in a } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Failure() }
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
