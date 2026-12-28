import XCTest
@testable import MarkdownShelf

/// Simulates a late reply even after the pairing was removed.
private actor TestConnection: ShelfConnection {
    private var failure: ShelfError?
    private var paused: String?
    private var continuation: CheckedContinuation<Void, Never>?
    private var revision: Double = 100
    private var text = "# First version"
    private(set) var fileRequests = 0

    func pause(_ op: String) { paused = op }
    func fail(_ error: ShelfError?) { failure = error }
    func edit(_ body: String, timestamp: Double) { revision = timestamp; text = body }
    func restart() {}
    func invalidate() {}

    func waitUntilPaused() async throws {
        for _ in 0..<200 {
            if continuation != nil { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw ShelfError.timedOut
    }

    func resume() {
        paused = nil
        continuation?.resume()
        continuation = nil
    }

    func request(_ op: String, _ fields: [String: String]) async throws -> ShelfMessage {
        if op == "file" { fileRequests += 1 }
        if op == paused { await withCheckedContinuation { continuation = $0 } }
        if let failure { throw failure }
        let file: [String: Any] = ["name": "Draft.md", "id": "draft", "modified": revision, "size": text.utf8.count]
        switch op {
        case "hello": return ShelfMessage(header: ["ok": true])
        case "recents", "list": return ShelfMessage(header: ["items": [file]])
        case "roots": return ShelfMessage(header: ["items": [["id": "docs", "name": "Docs"]]])
        case "file": return ShelfMessage(header: file, body: Data(text.utf8))
        case "link": return ShelfMessage(header: file)
        case "asset": return ShelfMessage(header: ["mime": "image/png"], body: Data([1, 2, 3]))
        default: throw ShelfError.remote("bad-request")
        }
    }
}

private let pairing = ShelfPairing(sid: "test-mac", name: "Test Mac", hosts: [], port: 47391,
                                   did: Data(0..<16).shelfHex, key: Data(0..<32).shelfBase64URL)
private let source = DocumentSource.mac(server: pairing.sid, id: "draft", name: "Draft.md")

@MainActor private final class Fixture {
    let directory = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    let pairings = PairingStore(account: UUID().uuidString)
    let client = TestConnection()
    let files: SavedFiles
    let library: Library

    init() {
        files = SavedFiles(in: directory)
        library = Library(files: files, pairings: pairings) { [client] _ in client }
    }

    var cacheExists: Bool {
        FileManager.default.fileExists(atPath: directory.appending(path: "Shelf/\(pairing.sid)").path)
    }

    deinit {
        try? pairings.save([])
        try? FileManager.default.removeItem(at: directory)
    }
}

final class LibraryTests: XCTestCase {
    @MainActor func testPairRefreshOfflineAndForgetAcrossRelaunches() async throws {
        let fixture = Fixture()
        let library = fixture.library
        try await library.pair(pairing)
        XCTAssertEqual(try fixture.pairings.load(), [pairing])
        await library.refreshAll()
        let root = try XCTUnwrap(library.macs.first?.folders.first)
        let place = FolderPlace(server: pairing.sid, item: root)
        let online = try await library.contents(of: place)
        XCTAssertEqual(online.items.map(\.name), ["Draft.md"])
        XCTAssertFalse(online.isSavedCopy)
        let file = try await library.load(source)
        XCTAssertEqual(file.text, "# First version")
        XCTAssertFalse(file.isSavedCopy)
        _ = try await library.image("icon.png", for: source)
        await fixture.client.fail(.closed)
        let offline = Library(files: fixture.files, pairings: fixture.pairings) { _ in fixture.client }
        XCTAssertEqual(offline.macs.first?.recents.first?.name, "Draft.md")
        let listing = try await offline.contents(of: place)
        let saved = try await offline.load(source)
        let image = try await offline.image("icon.png", for: source)
        XCTAssertTrue(listing.isSavedCopy)
        XCTAssertEqual(listing.items, online.items)
        XCTAssertTrue(saved.isSavedCopy)
        XCTAssertEqual(saved.text, file.text)
        XCTAssertEqual(image.data, Data([1, 2, 3]))
        XCTAssertEqual(image.mime, "image/png")
        try offline.forget(pairing.sid)
        XCTAssertNil(offline.saved(source))
        XCTAssertFalse(fixture.cacheExists)
        XCTAssertTrue(try fixture.pairings.load().isEmpty)
        XCTAssertTrue(Library(files: fixture.files, pairings: fixture.pairings).macs.isEmpty)
    }

    @MainActor func testMacClockChangesDoNotLeaveStaleOfflineCopy() async throws {
        let fixture = Fixture()
        try await fixture.library.pair(pairing)
        await fixture.library.refreshAll()
        XCTAssertEqual(fixture.library.saved(source)?.text, "# First version")
        await fixture.client.edit("# New version", timestamp: 80)
        await fixture.library.refreshAll()
        XCTAssertEqual(fixture.library.saved(source)?.text, "# New version")
    }

    @MainActor func testUnchangedFilesAreDownloadedOnce() async throws {
        let fixture = Fixture()
        try await fixture.library.pair(pairing)
        await fixture.library.refreshAll()
        for step in 1...20 {
            await fixture.client.edit("# Version \(step)", timestamp: 1_798_000_000 + Double(step) * 1.0123457)
            await fixture.library.refreshAll()
            let downloads = await fixture.client.fileRequests
            await fixture.library.refreshAll()
            let repeated = await fixture.client.fileRequests
            XCTAssertEqual(repeated, downloads, "Version \(step) was downloaded again without a change")
            XCTAssertEqual(fixture.library.saved(source)?.text, "# Version \(step)")
        }
    }

    @MainActor func testDeniedFilesAreNotServedFromOfflineCache() async throws {
        let fixture = Fixture()
        let library = fixture.library
        try await library.pair(pairing)
        await library.refreshAll()
        _ = try await library.image("icon.png", for: source)
        await fixture.client.fail(.remote("denied"))
        do {
            _ = try await library.load(source)
            XCTFail("Explicit refusal must remove the document")
        } catch { XCTAssertEqual(error as? ShelfError, .remote("denied")) }
        XCTAssertNil(library.saved(source))
        for reason in [ShelfError.remote("denied"), .closed] {
            await fixture.client.fail(reason)
            do {
                _ = try await library.image("icon.png", for: source)
                XCTFail("Explicit refusal must remove the image")
            } catch { XCTAssertEqual(error as? ShelfError, reason) }
        }
    }

    @MainActor func testCancelledPairDoesNotSaveCredentials() async throws {
        let fixture = Fixture()
        await fixture.client.pause("hello")
        let job = Task { try await fixture.library.pair(pairing) }
        try await fixture.client.waitUntilPaused()
        job.cancel()
        await fixture.client.resume()
        do { try await job.value; XCTFail("Cancelled pairing succeeded") } catch is CancellationError {}
        XCTAssertTrue(try fixture.pairings.load().isEmpty)
        XCTAssertTrue(fixture.library.macs.isEmpty)
    }

    @MainActor func testForgetWinsAgainstLateFileImageFolderAndLinkReplies() async throws {
        for op in ["file", "asset", "list", "link"] {
            let fixture = Fixture()
            let library = fixture.library
            try await library.pair(pairing)
            await library.refreshAll()
            let root = try XCTUnwrap(library.macs.first?.folders.first)
            await fixture.client.pause(op)
            let job = Task {
                switch op {
                case "file": _ = try await library.load(source)
                case "asset": _ = try await library.image("icon.png", for: source)
                case "list": _ = try await library.contents(of: FolderPlace(server: pairing.sid, item: root))
                default: _ = try await library.linked("next.md", from: source)
                }
            }
            try await fixture.client.waitUntilPaused()
            try library.forget(pairing.sid)
            await fixture.client.resume()
            do { try await job.value; XCTFail("\(op) returned after forget") } catch is CancellationError {}
            XCTAssertFalse(fixture.cacheExists, "\(op) restored a removed directory")
        }
    }

    @MainActor func testForgetWinsAgainstLateIndexAndPrefetchReplies() async throws {
        for op in ["recents", "roots", "file"] {
            let fixture = Fixture()
            let library = fixture.library
            try await library.pair(pairing)
            await fixture.client.pause(op)
            let job = Task { await library.refreshAll() }
            try await fixture.client.waitUntilPaused()
            try library.forget(pairing.sid)
            await fixture.client.resume()
            await job.value
            XCTAssertFalse(fixture.cacheExists, "\(op) restored a removed directory")
            XCTAssertTrue(library.macs.isEmpty)
        }
    }

    @MainActor func testReplacingAPairingKeepsOtherKeychainEntries() throws {
        let fixture = Fixture()
        var second = pairing
        second.sid = "another-mac"
        var replacement = pairing
        replacement.did = Data(16..<32).shelfHex
        try fixture.pairings.save([pairing, second])
        try fixture.pairings.save([replacement, second])
        XCTAssertEqual(try fixture.pairings.load(), [replacement, second])
        try fixture.pairings.save([second])
        XCTAssertEqual(try fixture.pairings.load(), [second])
    }

    @MainActor func testGitHubOutagesKeepTheSavedCopy() async throws {
        let fixture = Fixture()
        let location = try XCTUnwrap(GitHubLocation.parse("https://github.com/owner/project/blob/main/guide.md"))
        var reply: Result<String, Error> = .success("# Guide")
        let library = Library(files: fixture.files, pairings: fixture.pairings, gitHubText: { _ in try reply.get() })
        _ = try await library.load(.github(location))
        for error: Error in [GitHubError.rateLimited, GitHubError.failed(503), URLError(.notConnectedToInternet)] {
            reply = .failure(error)
            let copy = try await library.load(.github(location))
            XCTAssertEqual(copy.text, "# Guide")
            XCTAssertTrue(copy.isSavedCopy)
        }
        reply = .failure(GitHubError.notFound)
        do {
            _ = try await library.load(.github(location))
            XCTFail("A missing file must not look current")
        } catch GitHubError.notFound {}
    }

    @MainActor func testRelativeGitHubLinksStayOnTheSelectedRevision() async throws {
        let fixture = Fixture()
        let original = try XCTUnwrap(GitHubLocation.parse("https://github.com/owner/project/blob/v2/one/two/draft.md"))
        let linked = try await fixture.library.linked("../../../next file.md", from: .github(original))
        XCTAssertEqual(linked, .github(original.file("next file.md", ref: "v2")))
    }
}
