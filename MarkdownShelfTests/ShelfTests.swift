import CryptoKit
import XCTest
@testable import MarkdownShelf

final class ShelfChannelTests: XCTestCase {
    private let deviceID = Data(0 ..< 16)
    private let secret = Data(repeating: 7, count: 32)

    private func sessions(serverSecret: Data? = nil) throws -> (client: ShelfSession, server: ShelfSession) {
        let key = P256.KeyAgreement.PrivateKey()
        let hello = ShelfSession.clientHello(deviceID: deviceID, key: key)
        XCTAssertEqual(hello.count, ShelfWire.clientHelloLength)
        XCTAssertEqual(try ShelfSession.deviceID(inHello: hello), deviceID)
        let (server, reply) = try ShelfSession.server(hello: hello, secret: serverSecret ?? secret)
        return (try ShelfSession.client(hello: hello, reply: reply, key: key, secret: secret), server)
    }

    func testRoundTripInBothDirections() throws {
        let (client, server) = try sessions()
        for i in 0 ..< 3 {
            let request = try client.seal(ShelfMessage(header: ["op": "file", "n": i]))
            XCTAssertEqual(ShelfWire.frameLength(request.prefix(4)), request.count - 4)
            XCTAssertEqual(try server.open(request.dropFirst(4)).header["n"] as? Int, i)
            let reply = try server.seal(ShelfMessage(header: ["ok": true], body: Data("héllo \(i)".utf8)))
            XCTAssertEqual(try client.open(reply.dropFirst(4)).body, Data("héllo \(i)".utf8))
        }
    }

    func testWrongSecretCannotReadOrWrite() throws {
        let (client, server) = try sessions(serverSecret: Data(repeating: 8, count: 32))
        XCTAssertThrowsError(try server.open(try client.seal(ShelfMessage(header: ["op": "hello"])).dropFirst(4)))
        XCTAssertThrowsError(try client.open(try server.seal(ShelfMessage(header: ["ok": true])).dropFirst(4)))
    }

    func testReplayedAndAlteredFramesAreRejected() throws {
        let (client, server) = try sessions()
        let frame = try client.seal(ShelfMessage(header: ["op": "hello"])).dropFirst(4)
        _ = try server.open(frame)
        XCTAssertThrowsError(try server.open(frame))
        var next = Data(try client.seal(ShelfMessage(header: ["op": "hello"])).dropFirst(4))
        next[3] ^= 1
        XCTAssertThrowsError(try server.open(next))
    }

    /// The Android reader checks the same values.
    func testKnownAnswer() throws {
        let client = try P256.KeyAgreement.PrivateKey(rawRepresentation: Data(repeating: 1, count: 32))
        let serverKey = try P256.KeyAgreement.PrivateKey(rawRepresentation: Data(repeating: 2, count: 32))
        let hello = ShelfSession.clientHello(deviceID: deviceID, key: client)
        let (server, reply) = try ShelfSession.server(hello: hello, secret: secret, key: serverKey)
        let session = try ShelfSession.client(hello: hello, reply: reply, key: client, secret: secret)
        let request = try session.seal(ShelfMessage(header: ["op": "recents"]))
        let answer = try server.seal(ShelfMessage(header: ["ok": true], body: Data("# Hi".utf8)))
        let vector = [hello, reply, request, answer].map(\.shelfHex).joined(separator: "\n")
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../Companion/Shared/known-answer.txt").standardizedFileURL
        if !FileManager.default.fileExists(atPath: url.path) { try vector.write(to: url, atomically: true, encoding: .utf8) }
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), vector)
    }

    func testPairingCode() throws {
        let pairing = ShelfPairing(sid: "ab", name: "Tëst Mac", hosts: ["10.0.0.2"], port: 47391,
                                   did: deviceID.shelfHex, key: secret.shelfBase64URL)
        XCTAssertEqual(try ShelfPairing.parse(XCTUnwrap(pairing.url).absoluteString), pairing)
        var escaping = pairing
        escaping.sid = "../x"
        XCTAssertThrowsError(try ShelfPairing.parse(XCTUnwrap(escaping.url).absoluteString))
        for bad in ["", "https://pair?d=aa", "mdshelf://pair", "mdshelf://pair?d=!!!", "mdshelf://pair?d=e30"] {
            XCTAssertThrowsError(try ShelfPairing.parse(bad), bad)
        }
    }

    func testPairingValidatesIdentityAndAddressFields() throws {
        let pairing = ShelfPairing(sid: "a1-b2", name: "Tëst Mac", hosts: [], port: 47391,
                                   did: deviceID.shelfHex, key: secret.shelfBase64URL)
        func code(_ change: (inout ShelfPairing) -> Void) throws -> String {
            var edited = pairing
            change(&edited)
            return try XCTUnwrap(edited.url).absoluteString
        }
        XCTAssertEqual(try ShelfPairing.parse(code { _ in }), pairing, "Bonjour-only pairing should work")
        for id in ["GitHub", "github", String(repeating: "a", count: 64)] {
            XCTAssertThrowsError(try ShelfPairing.parse(code { $0.sid = id }), id)
        }
        for host in ["example.com", "1.2.3", "256.1.2.3", "192.168.1.1:80", "fe80::1", ""] {
            XCTAssertThrowsError(try ShelfPairing.parse(code { $0.hosts = [host] }), host)
        }
        XCTAssertThrowsError(try ShelfPairing.parse(code { $0.hosts = (1...9).map { "192.168.1.\($0)" } }))
        for name in ["", " \t ", "Line\nbreak", String(repeating: "é", count: 128)] {
            XCTAssertThrowsError(try ShelfPairing.parse(code { $0.name = name }), name)
        }
        XCTAssertThrowsError(try ShelfPairing.parse(code { _ in } + "&d=duplicate"))
    }
}

final class FolderAccessTests: XCTestCase {
    func testSuggestedFolderIsLocalToTheDocumentOrTheRequestedImage() {
        let document = URL(fileURLWithPath: "/Users/Example/Documents/project/README.md")
        XCTAssertNil(FolderAccess.requestedFolder(for: [], documentURL: document))
        XCTAssertEqual(FolderAccess.requestedFolder(for: ["/Users/Example/Documents/project/img/a.png",
                                                         "/Users/Example/Documents/project/img/b.png"],
                                                     documentURL: document)?.path, "/Users/Example/Documents/project")
        XCTAssertEqual(FolderAccess.requestedFolder(for: ["/Volumes/Archive/assets/a.png"],
                                                     documentURL: document)?.path, "/Volumes/Archive/assets")
    }

    func testStopSharingSurvivesRelaunchAndImageAccessIsNotAProject() throws {
        let suite = "org.markdownshelf.tests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let access = FolderAccess(defaults: defaults, sandboxed: false)
        let project = FileManager.default.temporaryDirectory
        let assets = project.deletingLastPathComponent()
        access.remember(assets, asProject: false)
        XCTAssertTrue(access.projectFolders.isEmpty)
        access.remember(project, asProject: true)
        access.remember(project, asProject: false)
        let reopened = FolderAccess(defaults: defaults, sandboxed: false)
        XCTAssertEqual(reopened.projectFolders.map(\.path), [project.standardizedFileURL.path])
        reopened.forgetProject(project)
        XCTAssertTrue(FolderAccess(defaults: defaults, sandboxed: false).projectFolders.isEmpty)
    }

    func testInvalidBookmarkCannotSilentlyShareAnotherDirectoryAtSamePath() throws {
        let suite = "org.markdownshelf.tests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let folder: [String: Any] = ["path": FileManager.default.temporaryDirectory.path, "project": true,
                                     "bookmark": Data("unavailable".utf8).base64EncodedString()]
        defaults.set(try JSONSerialization.data(withJSONObject: [folder]), forKey: "MPRememberedFolders")
        let access = FolderAccess(defaults: defaults, sandboxed: true)
        XCTAssertTrue(access.projectFolders.isEmpty)
    }
}

final class ShelfSharingTests: XCTestCase {
    func testPendingCodeExpiresAndIsNotRestored() throws {
        let now = Date()
        var settings = ShelfServer.Settings()
        XCTAssertNil(settings.beginPairing(now: now))
        settings.enabled = true
        let first = try XCTUnwrap(settings.beginPairing(now: now))
        XCTAssertNotNil(settings.activePhone(first.id, now: now.addingTimeInterval(599)))
        XCTAssertNil(settings.activePhone(first.id, now: now.addingTimeInterval(600)))
        XCTAssertTrue(settings.persistent.phones.isEmpty)
        let second = try XCTUnwrap(settings.beginPairing(now: now))
        XCTAssertNil(settings.activePhone(first.id, now: now))
        XCTAssertNotNil(settings.activePhone(second.id, now: now))
        settings.endPairing()
        XCTAssertNil(settings.activePhone(second.id, now: now))
    }

    func testDisablingSharingCancelsUnconfirmedCodesAndKeepsPairedPhones() throws {
        var settings = ShelfServer.Settings()
        settings.enabled = true
        let paired = try XCTUnwrap(settings.beginPairing())
        settings.phones[0].expires = nil
        let pending = try XCTUnwrap(settings.beginPairing())
        XCTAssertEqual(settings.persistent.phones.map(\.id), [paired.id])
        settings.enabled = false
        XCTAssertNil(settings.activePhone(paired.id))
        settings.enabled = true
        XCTAssertNotNil(settings.activePhone(paired.id))
        XCTAssertNil(settings.activePhone(pending.id))
    }

    func testGeneratedNameIsSafeForPairingCodes() throws {
        for name in [nil, " \n", "Notebook\tMac", String(repeating: "é", count: 300)] {
            let display = ShelfServer.displayName(name, fallback: "Mac")
            XCTAssertFalse(display.isEmpty)
            XCTAssertLessThanOrEqual(display.utf8.count, 255)
            XCTAssertNil(display.rangeOfCharacter(from: .controlCharacters))
            let settings = ShelfServer.Settings()
            let pairing = ShelfPairing(sid: settings.serverID, name: display, hosts: ["10.0.0.10"],
                                       port: 47391, did: Data(count: 16).shelfHex, key: Data(count: 32).shelfBase64URL)
            XCTAssertEqual(try ShelfPairing.parse(XCTUnwrap(pairing.url).absoluteString), pairing)
        }
    }
}

final class ShelfLibraryTests: XCTestCase {
    private var folder: URL!
    private var recents: [URL] = []
    private var roots: [URL] = []
    private var library: ShelfLibrary!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        for (path, text) in ["docs/a.md": "# A", "docs/pic.png": "png", "docs/secret.key": "s", "docs/.hidden.md": "h",
                             "project/README.md": "# P", "project/sub/deep.md": "deep", "project/img/p.png": "png",
                             "outside.md": "out", "outside.png": "png"] {
            let url = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("project/escape.md"),
                                                   withDestinationURL: folder.appendingPathComponent("outside.md"))
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("project/escape.png"),
                                                   withDestinationURL: folder.appendingPathComponent("outside.png"))
        recents = [folder.appendingPathComponent("docs/a.md")]
        roots = [folder.appendingPathComponent("project", isDirectory: true)]
        library = ShelfLibrary(name: "Mac", idKey: Data(count: 32), recents: { self.recents }, roots: { self.roots })
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    private func ask(_ header: [String: Any]) -> ShelfMessage { library.respond(to: ShelfMessage(header: header)) }
    private func items(_ header: [String: Any]) -> [[String: Any]] { ask(header).header["items"] as? [[String: Any]] ?? [] }
    private func id(_ name: String, in items: [[String: Any]]) throws -> String {
        try XCTUnwrap(items.first { $0["name"] as? String == name }?["id"] as? String)
    }

    func testRecentsAndFile() throws {
        let list = items(["op": "recents"])
        XCTAssertEqual(list.count, 1)
        XCTAssertEqual(list[0]["folder"] as? String, "docs")
        XCTAssertFalse("\(list)".contains(folder.path), "Paths must not leave the Mac")
        let reply = ask(["op": "file", "id": try id("a.md", in: list)])
        XCTAssertEqual(reply.body, Data("# A".utf8))
    }

    func testSameSecondChangesAreVisibleInRecentsAndFile() throws {
        let url = try XCTUnwrap(recents.first)
        let base: TimeInterval = 1_750_000_000
        for fraction in [0.125, 0.75] {
            let date = Date(timeIntervalSince1970: base + fraction)
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
            let list = items(["op": "recents"])
            let file = ask(["op": "file", "id": try id("a.md", in: list)])
            for entry in [try XCTUnwrap(list.first), file.header] {
                let modified = try XCTUnwrap(entry["modified"] as? NSNumber)
                XCTAssertEqual(modified.doubleValue, date.timeIntervalSince1970, accuracy: 0.001)
            }
        }
    }

    func testFileIDSurvivesRelaunch() throws {
        let known = try id("a.md", in: items(["op": "recents"]))
        library = ShelfLibrary(name: "Mac", idKey: Data(count: 32), recents: { self.recents }, roots: { self.roots })
        XCTAssertEqual(ask(["op": "file", "id": known]).body, Data("# A".utf8))
    }

    func testProjectListingHidesOtherFilesAndEscapes() throws {
        let root = try id("project", in: items(["op": "roots"]))
        XCTAssertEqual(items(["op": "list", "id": root]).compactMap { $0["name"] as? String }, ["img", "sub", "README.md"])
        let sub = try id("sub", in: items(["op": "list", "id": root]))
        XCTAssertEqual(items(["op": "list", "id": sub]).compactMap { $0["name"] as? String }, ["deep.md"])
    }

    func testAssetsStayInsideTheFolder() throws {
        let doc = try id("a.md", in: items(["op": "recents"]))
        XCTAssertEqual(ask(["op": "asset", "id": doc, "path": "pic.png"]).header["mime"] as? String, "image/png")
        for path in ["secret.key", "../outside.png", "../project/img/p.png", "/etc/passwd", ""] {
            XCTAssertEqual(ask(["op": "asset", "id": doc, "path": path]).header["ok"] as? Bool, false, path)
        }
        let readme = try id("README.md", in: items(["op": "list", "id": try id("project", in: items(["op": "roots"]))]))
        XCTAssertEqual(ask(["op": "asset", "id": readme, "path": "img/p.png"]).header["ok"] as? Bool, true)
        XCTAssertEqual(ask(["op": "asset", "id": readme, "path": "escape.png"]).header["error"] as? String, "denied")
    }

    func testLinks() throws {
        let readme = try id("README.md", in: items(["op": "list", "id": try id("project", in: items(["op": "roots"]))]))
        let deep = ask(["op": "link", "id": readme, "path": "sub/deep.md"])
        XCTAssertEqual(ask(["op": "file", "id": try XCTUnwrap(deep.header["id"] as? String)]).body, Data("deep".utf8))
        XCTAssertEqual(ask(["op": "link", "id": readme, "path": "../outside.md"]).header["error"] as? String, "denied")
        XCTAssertEqual(ask(["op": "link", "id": readme, "path": "escape.md"]).header["error"] as? String, "denied")
    }

    func testProjectLinksAndImagesRespectListingExclusions() throws {
        let project = folder.appendingPathComponent("project")
        let manager = FileManager.default
        for directory in [".internal", "node_modules"] {
            let hidden = project.appendingPathComponent(directory)
            try manager.createDirectory(at: hidden, withIntermediateDirectories: true)
            for file in ["a.md", "a.png"] {
                try Data("internal".utf8).write(to: hidden.appendingPathComponent(file))
            }
        }
        try manager.createSymbolicLink(at: project.appendingPathComponent("alias.md"),
                                       withDestinationURL: project.appendingPathComponent(".internal/a.md"))
        try Data("other".utf8).write(to: project.appendingPathComponent("other.json"))
        try manager.createSymbolicLink(at: project.appendingPathComponent("other.md"),
                                       withDestinationURL: project.appendingPathComponent("other.json"))
        let root = try id("project", in: items(["op": "roots"]))
        let files = items(["op": "list", "id": root])
        XCTAssertEqual(files.compactMap { $0["name"] as? String }, ["img", "sub", "README.md"])
        let readme = try id("README.md", in: files)
        for path in ["alias.md", "other.md", ".internal/a.md", "node_modules/a.md"] {
            XCTAssertEqual(ask(["op": "link", "id": readme, "path": path]).header["error"] as? String, "denied", path)
        }
        for path in [".internal/a.png", "node_modules/a.png"] {
            XCTAssertEqual(ask(["op": "asset", "id": readme, "path": path]).header["error"] as? String, "denied", path)
        }
    }

    func testReadingRechecksSizeAndTypeOnEveryRequest() throws {
        let url = try XCTUnwrap(recents.first)
        let file = try id("a.md", in: items(["op": "recents"]))
        let request = ["op": "file", "id": file]
        for count in [0, 257 * 1024, ShelfLibrary.maxDocument] {
            let data = Data(repeating: 65, count: count)
            try data.write(to: url, options: .atomic)
            let reply = ask(request)
            XCTAssertEqual(reply.header["ok"] as? Bool, true)
            XCTAssertEqual(reply.body, data)
        }
        try Data(repeating: 65, count: ShelfLibrary.maxDocument + 1).write(to: url, options: .atomic)
        XCTAssertEqual(ask(request).header["error"] as? String, "too-large")
        try Data([0xff, 0xfe]).write(to: url, options: .atomic)
        XCTAssertEqual(ask(request).header["error"] as? String, "unreadable")
    }

    func testAccessEndsWhenSharingStops() throws {
        let doc = try id("a.md", in: items(["op": "recents"]))
        let root = try id("project", in: items(["op": "roots"]))
        let readme = try id("README.md", in: items(["op": "list", "id": root]))
        recents = []
        roots = []
        XCTAssertEqual(ask(["op": "file", "id": doc]).header["error"] as? String, "denied")
        XCTAssertEqual(ask(["op": "file", "id": readme]).header["error"] as? String, "denied")
        XCTAssertEqual(ask(["op": "list", "id": root]).header["error"] as? String, "denied")
    }

    func testUnknownRequests() {
        XCTAssertEqual(ask(["op": "write"]).header["error"] as? String, "bad-request")
        XCTAssertEqual(ask(["op": "file", "id": "nope"]).header["error"] as? String, "unknown")
    }
}

final class GitHubTests: XCTestCase {
    @MainActor func testClosingWindowCancelsPendingRequest() {
        let opener = GitHubOpener()
        let started = expectation(description: "request started")
        let cancelled = expectation(description: "request cancelled")
        opener.perform {
            started.fulfill()
            do {
                try await Task.sleep(nanoseconds: 10_000_000_000)
                XCTFail("Closing the window should cancel the request")
            } catch is CancellationError { cancelled.fulfill() }
            catch { XCTFail(error.localizedDescription) }
        }
        wait(for: [started], timeout: 3)
        opener.windowWillClose(Notification(name: NSWindow.willCloseNotification))
        wait(for: [cancelled], timeout: 3)
    }

    func testAddresses() {
        let blob = GitHubLocation.parse("https://github.com/o/r/blob/main/docs/a%20b.md#top")
        XCTAssertEqual(blob, GitHubLocation(owner: "o", repo: "r", ref: "main", path: "docs/a b.md", isFile: true))
        XCTAssertEqual(blob?.rawURL?.absoluteString, "https://raw.githubusercontent.com/o/r/main/docs/a%20b.md")
        XCTAssertEqual(GitHubLocation.parse("o/r"), GitHubLocation(owner: "o", repo: "r"))
        XCTAssertEqual(GitHubLocation.parse("github.com/o/r.git"), GitHubLocation(owner: "o", repo: "r"))
        XCTAssertEqual(GitHubLocation.parse("https://github.com/o/r/tree/dev/docs"),
                       GitHubLocation(owner: "o", repo: "r", ref: "dev", path: "docs"))
        XCTAssertEqual(GitHubLocation.parse("https://raw.githubusercontent.com/o/r/refs/heads/main/a.md"),
                       GitHubLocation(owner: "o", repo: "r", ref: "main", path: "a.md", isFile: true))
        for bad in ["", "o", "https://example.com/o/r", "file:///etc/passwd", "https://github.com/o/r/issues/12",
                    "https://github.com/o/r/issues", "https://github.com/o/r/tree/main/./foo",
                    "https://github.com/o/r/blob/main/../foo", "https://user:password@github.com/o/r",
                    "https://github.com:8080/o/r", "https://github.com/o/r/blob/main/"] {
            XCTAssertNil(GitHubLocation.parse(bad), bad)
        }
    }

    func testRelativeImages() {
        let html = "<img src=\"a.png\" alt=\"x\"><img alt=\"y\" src=\"../b.png\"><img src=\"https://e.com/c.png\">"
        XCTAssertEqual(GitHubOpener.html(html, resolvingImagesAgainst: URL(string: "https://raw.githubusercontent.com/o/r/main/docs/")!),
                       "<img src=\"https://raw.githubusercontent.com/o/r/main/docs/a.png\" alt=\"x\"><img alt=\"y\" src=\"https://raw.githubusercontent.com/o/r/main/b.png\"><img src=\"https://e.com/c.png\">")
    }
}

final class WordExporterTests: XCTestCase {
    func testImportedDocumentsDoNotEmbedLocalImages() throws {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: folder) }
        let image = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2,
                                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                                   isPlanar: false, colorSpaceName: .deviceRGB,
                                                   bytesPerRow: 0, bitsPerPixel: 0))
        let png = try XCTUnwrap(image.representation(using: .png, properties: [:]))
        let file = folder.appendingPathComponent("example.png")
        try png.write(to: file)
        let source = "<p><img src=\"\(file.absoluteString)\" alt=\"photo\"></p>"
        let saved = folder.appendingPathComponent("notes.md")
        let remote = URL(string: "https://raw.githubusercontent.com/o/r/main/")
        let media = Data("word/media/image1.png".utf8)
        XCTAssertNotNil(try WordExporter.data(html: source, title: "local", baseURL: saved).range(of: media))
        for document in [nil, remote, folder.appendingPathComponent("sub/folder.md")] {
            let data = try WordExporter.data(html: source, title: "remote", baseURL: document)
            XCTAssertNil(data.range(of: media))
            XCTAssertNotNil(data.range(of: Data("[photo]".utf8)))
        }
        let inline = "<p><img src=\"data:image/png;base64,\(png.base64EncodedString())\"></p>"
        XCTAssertNotNil(try WordExporter.data(html: inline, title: "inline", baseURL: remote).range(of: media))
    }

    func testDocumentStructure() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 10, pixelsHigh: 5, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        try rep.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent("p.png"))
        let html = """
        <h1>Tïtle &amp; more</h1><p>Some <strong>bold</strong> <a href="https://e.com/?a=1&amp;b=2">link</a> <mark>hi</mark></p>
        <ul><li>one<ol><li>nested</li></ol></li><li><input type="checkbox" checked> done</li></ul><ol start="3"><li>three</li></ol>
        <pre><code>a &lt; b\n  c</code></pre><blockquote><p>quote</p></blockquote>
        <table><thead><tr>
        <th>H</th>
        <th align="right">N</th>
        </tr></thead><tbody><tr><td>x</td><td align="right">1</td></tr></tbody></table>
        <p><img src="p.png" alt="pic"></p>
        """
        let data = try WordExporter.data(html: html, title: "T", baseURL: folder.appendingPathComponent("doc.md"))
        let file = folder.appendingPathComponent("out.docx")
        try data.write(to: file)
        func part(_ name: String) throws -> String {
            let process = Process(), pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
            process.arguments = ["-p", file.path, name]
            process.standardOutput = pipe
            try process.run()
            let output = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0, name)
            return String(decoding: output, as: UTF8.self)
        }
        let body = try part("word/document.xml")
        for name in ["word/document.xml", "word/styles.xml", "word/numbering.xml", "word/_rels/document.xml.rels", "[[]Content_Types].xml", "docProps/core.xml"] {
            XCTAssertNoThrow(try XMLDocument(xmlString: try part(name)), name)
        }
        for expected in ["Heading1", "Tïtle &amp; more", "<w:b/>", "<w:hyperlink", "w:highlight", "w:ilvl w:val=\"1\"", "☑",
                         "a &lt; b", "w:val=\"Quote\"", "<w:tblHeader/>", "<w:jc w:val=\"right\"/>", "<w:drawing>"] {
            XCTAssertTrue(body.contains(expected), "\(expected) missing in \(body)")
        }
        XCTAssertEqual(body.components(separatedBy: "<w:gridCol ").count - 1, 2)
        XCTAssertTrue(try part("word/numbering.xml").contains("<w:startOverride w:val=\"3\"/>"))
        let text = try NSAttributedString(url: file, options: [.documentType: NSAttributedString.DocumentType.officeOpenXML],
                                          documentAttributes: nil).string
        XCTAssertTrue(text.contains("nested") && text.contains("quote"), text)
    }
}

/// A private URLSession stub keeps network coverage deterministic and offline.
private final class ShelfGitHubResponse: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, let client else { return }
        let name = url.lastPathComponent
        let response = HTTPURLResponse(url: url, statusCode: Int(name) ?? 200, httpVersion: "HTTP/1.1",
                                       headerFields: name == "announced" ? ["Content-Length": "10000001"] : [:])!
        client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if name == "stalled" { return }
        if ["boundary", "over"].contains(name) {
            let chunk = Data(repeating: 1, count: 1_000_000)
            for _ in 0 ..< 10 { client.urlProtocol(self, didLoad: chunk) }
            if name == "over" { client.urlProtocol(self, didLoad: Data([2])) }
        } else {
            client.urlProtocol(self, didLoad: Data("small".utf8))
        }
        client.urlProtocolDidFinishLoading(self)
    }
}

final class ShelfGitHubTransferTests: XCTestCase {
    private func fetch(_ path: String) async throws -> Data {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ShelfGitHubResponse.self]
        return try await GitHubClient.get(URL(string: "https://raw.githubusercontent.com/org/repo/main/" + path),
                                         configuration: configuration)
    }

    func testResponsesAreBoundedWithOrWithoutALength() async throws {
        let small = try await fetch("normal")
        XCTAssertEqual(small, Data("small".utf8))
        let full = try await fetch("boundary")
        XCTAssertEqual(full.count, 10_000_000)
        for path in ["announced", "over"] {
            do {
                _ = try await fetch(path)
                XCTFail("Accepted oversized response: \(path)")
            } catch GitHubError.tooLarge {}
        }
    }

    func testHttpErrorsAreDistinguished() async throws {
        for status in ["403", "404", "429", "503"] {
            do {
                _ = try await fetch(status)
                XCTFail("Accepted HTTP \(status)")
            } catch GitHubError.notFound { XCTAssertEqual(status, "404") }
            catch GitHubError.rateLimited { XCTAssertTrue(["403", "429"].contains(status)) }
            catch GitHubError.failed(let code) { XCTAssertEqual(code, 503) }
        }
    }

    func testCancelPendingRequest() async throws {
        let transfer = Task { try await fetch("stalled") }
        try await Task.sleep(nanoseconds: 50_000_000)
        transfer.cancel()
        do {
            _ = try await transfer.value
            XCTFail("Cancelled request returned data")
        } catch is CancellationError {}
    }

    func testRepositoryListingAndRelativeLinks() throws {
        let folder = try XCTUnwrap(GitHubLocation.parse("https://github.com/o/r/tree/main/sub"))
        let response = Data(#"{"tree":[{"type":"blob","path":"sub/deeper/file.md"},{"type":"blob","path":"sub/start.MD"},{"type":"blob","path":"sub/about.png"},{"type":"blob","path":"sub2/other.md"}]}"#.utf8)
        XCTAssertEqual(try GitHubClient.markdownFiles(in: folder, data: response), ["sub/start.MD", "sub/deeper/file.md"])
        let partial = Data(#"{"truncated":true,"tree":[]}"#.utf8)
        XCTAssertThrowsError(try GitHubClient.markdownFiles(in: folder, data: partial)) { error in
            guard case GitHubError.incompleteListing = error else { return XCTFail("\(error)") }
        }
        let doc = folder.file("sub/deep/file.md", ref: "main")
        XCTAssertEqual(doc.resolve("../pic.png"), "sub/pic.png")
        XCTAssertEqual(doc.resolve("/pic.png"), "pic.png")
        XCTAssertEqual(doc.resolve("../../../pic.png"), "pic.png")
        XCTAssertEqual(doc.resolve("a b.png"), "sub/deep/a b.png")
    }
}
