import Cocoa
import CryptoKit
import Network

/// Shares recent documents with paired phones over the local network.
/// Off until the user turns it on. See Companion/PROTOCOL.md.
@objc(MPShelfServer) final class ShelfServer: NSObject, ObservableObject {
    @objc(sharedServer) static let shared = ShelfServer()

    struct Phone: Codable, Identifiable {
        var id: String
        var name: String
        var secret: String
        var lastSeen: Date?
        /// Set until the phone first connects.
        var expires: Date?
    }

    struct Settings: Codable {
        var enabled = false {
            didSet { if !enabled { endPairing() } }
        }
        var serverID = ShelfServer.random(8).shelfHex
        var idKey = ShelfServer.random(32)
        var phones: [Phone] = []

        // An unused QR code is valid only while its pairing window is open.
        // Never save its credentials to disk or revive those saved by older builds.
        var persistent: Settings {
            var copy = self
            copy.endPairing()
            return copy
        }

        mutating func beginPairing(now: Date = Date()) -> Phone? {
            guard enabled else { return nil }
            endPairing()
            let phone = Phone(id: ShelfServer.random(16).shelfHex, name: "Phone",
                              secret: ShelfServer.random(32).shelfBase64URL,
                              lastSeen: nil, expires: now.addingTimeInterval(600))
            phones.append(phone)
            return phone
        }

        mutating func endPairing() { phones.removeAll { $0.expires != nil } }

        func activePhone(_ id: String, now: Date = Date()) -> Phone? {
            guard enabled else { return nil }
            return phones.first { $0.id == id && ($0.expires ?? .distantFuture) > now }
        }
    }

    @Published private(set) var enabled = false
    @Published private(set) var phones: [Phone] = []
    @Published private(set) var status = "Off"
    @Published private(set) var pairing: ShelfPairing?
    @Published private(set) var readyPort: UInt16?
    @Published private(set) var saveError: String?

    private let queue = DispatchQueue(label: "org.markdownshelf.server")
    private var settings = Settings()
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: Connection] = [:]
    private var activity: NSObjectProtocol?
    private var library: ShelfLibrary!

    static func random(_ count: Int) -> Data {
        SymmetricKey(size: .init(bitCount: count * 8)).withUnsafeBytes { Data($0) }
    }

    /// Readable only by this user. Any program that could read it could also
    /// read the documents it protects, so the keychain would add only prompts.
    private static let settingsURL: URL = {
        // The Debug app can run alongside a production install. Never share a
        // pairing store (or start serving production phones) during its tests.
        let name = Bundle.main.infoDictionary?["CFBundleName"] as? String ?? "Markdown Shelf"
        let supportName = Bundle.main.bundleIdentifier?.hasSuffix("-debug") == true ? name + " Debug" : name
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(supportName, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("phones.json")
    }()

    // Both readers limit the UTF-8 length of names in pairing codes.
    static func displayName(_ name: String?, fallback: String) -> String {
        let clean = (name ?? "").components(separatedBy: .controlCharacters).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var result = ""
        for character in clean {
            guard result.utf8.count + character.utf8.count <= 255 else { break }
            result.append(character)
        }
        return result.isEmpty ? fallback : result
    }

    private var computerName: String { Self.displayName(Host.current().localizedName, fallback: "Mac") }

    private override init() {
        super.init()
        if let data = try? Data(contentsOf: Self.settingsURL),
           let saved = try? JSONDecoder().decode(Settings.self, from: data) { settings = saved.persistent }
        library = ShelfLibrary(
            name: computerName, idKey: settings.idKey,
            recents: { DispatchQueue.main.sync { Self.recents() } },
            roots: { DispatchQueue.main.sync { FolderAccess.shared.projectFolders } })
        phones = settings.phones.filter { $0.expires == nil }
    }

    /// Leaves out the app's own help pages, which open from the temporary folder.
    private static func recents() -> [URL] {
        let temporary = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path + "/"
        return NSDocumentController.shared.recentDocumentURLs.filter { !$0.resolvingSymlinksInPath().path.hasPrefix(temporary) }
    }

    /// Main thread only.
    private func save() {
        let saved = settings.persistent
        phones = saved.phones
        do {
            let data = try JSONEncoder().encode(saved)
            let path = Self.settingsURL.path
            if !FileManager.default.fileExists(atPath: path) {
                FileManager.default.createFile(atPath: path, contents: nil, attributes: [.posixPermissions: 0o600])
            }
            try data.write(to: Self.settingsURL, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
            saveError = nil
        } catch {
            saveError = "Couldn’t save sharing changes. Earlier settings may return when you restart. " + error.localizedDescription
        }
    }

    func retrySave() { save() }

    @objc func startIfEnabled() {
        if settings.enabled { start() }
    }

    func setEnabled(_ on: Bool) {
        settings.enabled = on
        save()
        on ? start() : stop()
    }

    private func start() {
        guard listener == nil else { return }
        enabled = true
        status = "Starting…"
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                         reason: "Sharing documents with a phone")
        listen(on: NWEndpoint.Port(rawValue: ShelfWire.defaultPort)!)
    }

    private func listen(on port: NWEndpoint.Port) {
        do {
            let listener = try NWListener(using: .tcp, on: port)
            listener.service = NWListener.Service(name: settings.serverID, type: ShelfWire.serviceType)
            listener.newConnectionHandler = { [weak self] in self?.accept($0) }
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                DispatchQueue.main.async {
                    guard let self = self, let listener = listener, self.listener === listener else { return }
                    switch state {
                    case .ready:
                        self.readyPort = listener.port?.rawValue
                        self.status = "Ready for your phone"
                    case .waiting(let error) where error != .posix(.EADDRINUSE):
                        self.readyPort = nil
                        self.endPairing()
                        self.status = error.localizedDescription
                    case .failed(let error), .waiting(let error):
                        self.readyPort = nil
                        self.endPairing()
                        listener.cancel()
                        if port != .any { self.listen(on: .any) } else { self.status = error.localizedDescription }
                    default: break
                    }
                }
            }
            self.listener = listener
            listener.start(queue: queue)
        } catch {
            status = error.localizedDescription
        }
    }

    private func stop() {
        listener?.cancel()
        listener = nil
        readyPort = nil
        queue.async {
            self.connections.values.forEach { $0.close() }
            self.connections = [:]
        }
        activity.map(ProcessInfo.processInfo.endActivity)
        activity = nil
        pairing = nil
        enabled = false
        status = "Off"
    }

    // MARK: Pairing

    func beginPairing() {
        guard let port = readyPort, let phone = settings.beginPairing() else { return }
        pairing = ShelfPairing(sid: settings.serverID, name: computerName, hosts: Self.addresses(),
                               port: port, did: phone.id, key: phone.secret)
        DispatchQueue.main.asyncAfter(deadline: .now() + 600) { [weak self, id = phone.id] in
            if self?.pairing?.did == id { self?.endPairing() }
        }
    }

    func endPairing() {
        pairing = nil
        settings.endPairing()
    }

    func remove(_ phone: Phone) {
        settings.phones.removeAll { $0.id == phone.id }
        save()
        queue.async { self.connections.values.filter { $0.phoneID == phone.id }.forEach { $0.close() } }
    }

    private static func addresses() -> [String] {
        var result: [String] = [], first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return [] }
        defer { freeifaddrs(first) }
        for item in sequence(first: first, next: { $0?.pointee.ifa_next }) {
            guard let entry = item?.pointee, let address = entry.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  entry.ifa_flags & UInt32(IFF_UP) != 0, entry.ifa_flags & UInt32(IFF_LOOPBACK) == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0
            else { continue }
            let text = String(cString: host)
            if !text.hasPrefix("169.254."), !result.contains(text) { result.append(text) }
        }
        return Array(result.prefix(4))
    }

    // MARK: Connections (on `queue`)

    private func accept(_ connection: NWConnection) {
        guard connections.count < 16 else { return connection.cancel() }
        let client = Connection(connection, queue: queue, server: self)
        connections[ObjectIdentifier(client)] = client
        client.start()
    }

    fileprivate func ended(_ client: Connection) { connections[ObjectIdentifier(client)] = nil }

    fileprivate func secret(for id: String) -> Data? {
        DispatchQueue.main.sync {
            settings.activePhone(id).flatMap { Data(shelfBase64URL: $0.secret) }
        }
    }

    /// Called after the phone has proved it holds the secret.
    fileprivate func answer(_ request: ShelfMessage, from id: String) -> ShelfMessage {
        if request.header["op"] as? String == "hello" {
            let name = Self.displayName(request.header["device"] as? String, fallback: "Phone")
            DispatchQueue.main.sync {
                guard let i = settings.phones.firstIndex(where: { $0.id == id }) else { return }
                if settings.phones[i].expires != nil { pairing = nil }
                settings.phones[i].expires = nil
                settings.phones[i].name = name
                settings.phones[i].lastSeen = Date()
                save()
            }
        }
        return library.respond(to: request)
    }

    fileprivate final class Connection {
        private let connection: NWConnection
        private let queue: DispatchQueue
        private weak var server: ShelfServer?
        private var session: ShelfSession?
        private var verified = false
        private(set) var phoneID = ""

        init(_ connection: NWConnection, queue: DispatchQueue, server: ShelfServer) {
            self.connection = connection
            self.queue = queue
            self.server = server
        }

        func start() {
            connection.stateUpdateHandler = { [weak self] state in
                switch state {
                case .failed, .cancelled: self?.finish()
                default: break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 8) { [weak self] in
                if self?.verified == false { self?.close() }
            }
            read(ShelfWire.clientHelloLength) { [weak self] in self?.handshake($0) }
        }

        func close() { connection.cancel() }

        private func finish() {
            connection.stateUpdateHandler = nil
            server?.ended(self)
        }

        private func read(_ count: Int, then: @escaping (Data) -> Void) {
            connection.receive(minimumIncompleteLength: count, maximumLength: count) { [weak self] data, _, _, _ in
                guard let data = data, data.count == count else { self?.close(); return }
                then(data)
            }
        }

        private func handshake(_ hello: Data) {
            guard let id = try? ShelfSession.deviceID(inHello: hello).shelfHex, let secret = server?.secret(for: id),
                  let result = try? ShelfSession.server(hello: hello, secret: secret) else { return close() }
            phoneID = id
            session = result.session
            send(result.reply)
        }

        private func send(_ data: Data) {
            connection.send(content: data, completion: .contentProcessed { [weak self] error in
                error == nil ? self?.readFrame() : self?.close()
            })
        }

        private func readFrame() {
            read(4) { [weak self] prefix in
                let length = ShelfWire.frameLength(prefix)
                guard length > 16, length <= ShelfWire.maxRequest else { self?.close(); return }
                self?.read(length) { self?.handle($0) }
            }
        }

        private func handle(_ payload: Data) {
            guard let server = server, let session = session, let request = try? session.open(payload) else { return close() }
            guard verified || request.header["op"] as? String == "hello" else { return close() }
            verified = true
            guard server.secret(for: phoneID) != nil, let frame = try? session.seal(server.answer(request, from: phoneID))
            else { return close() }
            send(frame)
        }
    }
}
