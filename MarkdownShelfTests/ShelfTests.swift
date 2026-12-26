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
        for bad in ["", "o", "https://example.com/o/r", "file:///etc/passwd", "https://github.com/o/r/issues/12"] {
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
