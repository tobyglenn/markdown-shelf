import CryptoKit
import Foundation
import Network

protocol ShelfConnection: Actor {
    func request(_ op: String, _ fields: [String: String]) async throws -> ShelfMessage
    func restart()
    func invalidate()
}

/// Talks to one paired Mac. Requests run one at a time over a connection that
/// is reopened when needed.
actor ShelfClient: ShelfConnection {
    private struct Link {
        var connection: NWConnection
        var session: ShelfSession
    }

    let pairing: ShelfPairing
    private let deviceName: String
    private var link: Link?
    private var failedAt: Date?
    private var last: UUID?
    private var requests: [UUID: Task<ShelfMessage, Error>] = [:]
    private var invalidated = false

    init(pairing: ShelfPairing, deviceName: String) {
        self.pairing = pairing
        self.deviceName = deviceName
    }

    func request(_ op: String, _ fields: [String: String] = [:]) async throws -> ShelfMessage {
        try Task.checkCancellation()
        guard !invalidated else { throw CancellationError() }
        let previous = last.flatMap { requests[$0] }
        let id = UUID()
        let task = Task { () throws -> ShelfMessage in
            _ = await previous?.result
            try Task.checkCancellation()
            return try await self.perform(op, fields)
        }
        last = id
        requests[id] = task
        defer {
            requests[id] = nil
            if last == id { last = nil }
        }
        let reply = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: { task.cancel() }
        try Task.checkCancellation()
        guard !invalidated else { throw CancellationError() }
        guard reply.header["ok"] as? Bool == true else {
            throw ShelfError.remote(reply.header["error"] as? String ?? "unreadable")
        }
        return reply
    }

    private func disconnect() {
        link?.connection.cancel()
        link = nil
    }

    /// A forgotten or replaced pairing must never reopen its connection.
    func invalidate() {
        invalidated = true
        for task in requests.values { task.cancel() }
        disconnect()
    }

    /// Gives up on a connection that may have died in the background, so the next request opens a new one at once.
    func restart() {
        failedAt = nil
        disconnect()
    }

    private func perform(_ op: String, _ fields: [String: String]) async throws -> ShelfMessage {
        let message = ShelfMessage(header: fields.merging(["op": op]) { a, _ in a })
        if let open = link {
            // The Mac may have gone away since the last request, so try once more on a new connection.
            if let reply = try? await Self.exchange(message, over: open) { return reply }
            disconnect()
            try Task.checkCancellation()
        }
        // A page with many pictures shouldn't wait for each one while the Mac is away.
        if let failedAt, failedAt.timeIntervalSinceNow > -5 { throw ShelfError.closed }
        let open: Link
        do { open = try await connect() } catch {
            try Task.checkCancellation()
            failedAt = Date()
            throw error
        }
        guard !Task.isCancelled, !invalidated else {
            open.connection.cancel()
            throw CancellationError()
        }
        failedAt = nil
        link = open
        do {
            let hello = try await Self.exchange(ShelfMessage(header: ["op": "hello", "device": deviceName]), over: open)
            if op == "hello" || hello.header["ok"] as? Bool != true { return hello }
            try Task.checkCancellation()
            return try await Self.exchange(message, over: open)
        } catch {
            disconnect()
            throw error
        }
    }

    /// Tries Bonjour and every known address at once and keeps the first that answers.
    private func connect() async throws -> Link {
        guard let deviceID = pairing.deviceID, let secret = pairing.secret,
              let port = NWEndpoint.Port(rawValue: pairing.port) else { throw ShelfError.badPairingCode }
        var endpoints: [NWEndpoint] = [.service(name: pairing.sid, type: ShelfWire.serviceType, domain: "local.", interface: nil)]
        endpoints += pairing.hosts.map { .hostPort(host: NWEndpoint.Host($0), port: port) }
        return try await withThrowingTaskGroup(of: Link.self) { group in
            for endpoint in endpoints {
                group.addTask { try await Self.open(endpoint, deviceID: deviceID, secret: secret) }
            }
            var failure: Error = ShelfError.closed
            while let result = await group.nextResult() {
                switch result {
                case .success(let link):
                    group.cancelAll()
                    while let extra = await group.nextResult() { (try? extra.get())?.connection.cancel() }
                    return link
                case .failure(let error): failure = error
                }
            }
            throw failure
        }
    }

    private static func open(_ endpoint: NWEndpoint, deviceID: Data, secret: Data) async throws -> Link {
        let connection = NWConnection(to: endpoint, using: .tcp)
        do {
            return try await within(6, cancelling: connection) {
                connection.start(queue: .global(qos: .userInitiated))
                let key = P256.KeyAgreement.PrivateKey()
                let hello = ShelfSession.clientHello(deviceID: deviceID, key: key)
                try await send(hello, over: connection)
                let reply = try await receive(ShelfWire.serverHelloLength, over: connection)
                return Link(connection: connection,
                            session: try ShelfSession.client(hello: hello, reply: reply, key: key, secret: secret))
            }
        } catch {
            connection.cancel()
            throw error
        }
    }

    private static func exchange(_ message: ShelfMessage, over link: Link) async throws -> ShelfMessage {
        try await within(30, cancelling: link.connection) {
            try await send(try link.session.seal(message), over: link.connection)
            let length = ShelfWire.frameLength(try await receive(4, over: link.connection))
            guard length > 16, length <= ShelfWire.maxResponse else { throw ShelfError.badFrame }
            return try link.session.open(try await receive(length, over: link.connection))
        }
    }

    private static func within<T>(_ seconds: Double, cancelling connection: NWConnection,
                                  _ work: @escaping () async throws -> T) async throws -> T {
        let timer = Task {
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            connection.cancel()
        }
        defer { timer.cancel() }
        return try await withTaskCancellationHandler(operation: work) { connection.cancel() }
    }

    private static func send(_ data: Data, over connection: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { done.resume(throwing: error) } else { done.resume() }
            })
        }
    }

    private static func receive(_ count: Int, over connection: NWConnection) async throws -> Data {
        try await withCheckedThrowingContinuation { done in
            connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, error in
                if let data, data.count == count { done.resume(returning: data) }
                else { done.resume(throwing: error ?? ShelfError.closed) }
            }
        }
    }
}
