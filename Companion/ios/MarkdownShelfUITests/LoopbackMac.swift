import CryptoKit
import Foundation
import Network

/// Test-only Mac peer. Only loopback clients can reach it, and only the test
/// documents in the temporary folder are available to the actual Mac library.
final class LoopbackMac {
    private let queue = DispatchQueue(label: "org.markdownshelf.test-peer")
    private let listener: NWListener
    private let directory: URL
    private let library: ShelfLibrary
    private let secret = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    private let deviceID = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
    private var connections: [NWConnection] = []
    private var stopped = false
    let note: URL

    init(in parent: URL = .temporaryDirectory) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        directory = parent.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let folder = directory.appending(path: "Travel", directoryHint: .isDirectory)
        note = folder.appending(path: "Launch Notes.md")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "# On the trail\n\nA **saved** document.\n\n[Packing list](Packing.md)\n".write(to: note, atomically: true, encoding: .utf8)
        try "# Trail essentials\n\n- [x] Water\n- [ ] Compass\n".write(to: folder.appending(path: "Packing.md"), atomically: true, encoding: .utf8)
        library = ShelfLibrary(name: "Test Mac", idKey: Data(0..<32), recents: { [note] in [note] }, roots: { [folder] })
    }

    func start(host: String = "127.0.0.1") async throws -> ShelfPairing {
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return connection.cancel() }
            self.connections.append(connection)
            connection.start(queue: self.queue)
            self.receive(connection, count: ShelfWire.clientHelloLength) { [weak self] hello in
                guard let self, try ShelfSession.deviceID(inHello: hello) == self.deviceID else { throw ShelfError.closed }
                let result = try ShelfSession.server(hello: hello, secret: self.secret)
                self.send(result.reply, on: connection, session: result.session)
            }
        }
        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { [weak listener] state in
                guard let listener else { return }
                switch state {
                case .ready:
                    listener.stateUpdateHandler = nil
                    if let port = listener.port { continuation.resume(returning: port.rawValue) }
                    else { continuation.resume(throwing: ShelfError.closed) }
                case .failed(let error), .waiting(let error):
                    listener.stateUpdateHandler = nil
                    continuation.resume(throwing: error)
                default: break
                }
            }
            listener.start(queue: queue)
        }
        return ShelfPairing(sid: String(deviceID.shelfHex.prefix(16)), name: "Test Mac", hosts: [host],
                            port: port, did: deviceID.shelfHex, key: secret.shelfBase64URL)
    }

    func stop() {
        queue.sync {
            guard !stopped else { return }
            stopped = true
            listener.cancel()
            connections.filter { $0.state != .cancelled }.forEach { $0.cancel() }
            connections.removeAll()
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func receive(_ connection: NWConnection, count: Int, then: @escaping (Data) throws -> Void) {
        connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, _ in
            guard let data, data.count == count else { return connection.cancel() }
            do { try then(data) } catch { connection.cancel() }
        }
    }

    private func send(_ data: Data, on connection: NWConnection, session: ShelfSession) {
        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            guard let self, error == nil else { return connection.cancel() }
            self.receive(connection, count: 4) { [weak self] prefix in
                let count = ShelfWire.frameLength(prefix)
                guard let self, count > 16, count <= ShelfWire.maxRequest else { throw ShelfError.badFrame }
                self.receive(connection, count: count) { [weak self] payload in
                    guard let self else { throw ShelfError.closed }
                    let reply = self.library.respond(to: try session.open(payload))
                    self.send(try session.seal(reply), on: connection, session: session)
                }
            }
        })
    }
}
