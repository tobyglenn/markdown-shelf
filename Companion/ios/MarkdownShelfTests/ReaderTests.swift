import PDFKit
import WebKit
import XCTest
@testable import MarkdownShelf

final class ReaderTests: XCTestCase {
    func testTemporaryExportSurvivesUntilReleased() throws {
        var file: SharedFile? = try SharedFile(Data("text".utf8), name: "project/Doc.md")
        let url = try XCTUnwrap(file?.url)
        XCTAssertEqual(url.lastPathComponent, "project-Doc.md")
        XCTAssertEqual(try Data(contentsOf: url), Data("text".utf8))
        file = nil
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path))
    }

    @MainActor func testClosingReaderReleasesWebView() {
        weak var weakPage: ReaderPage?
        autoreleasepool {
            let page = ReaderPage()
            _ = page.view
            weakPage = page
        }
        XCTAssertNil(weakPage)
    }

    @MainActor func testSimultaneousFirstRendersAndWebProcessRecovery() async throws {
        let page = ReaderPage()
        let a = Task { try await page.show("# First", scale: 1) }
        let b = Task { try await page.show("# Second", scale: 1) }
        try await a.value
        try await b.value
        XCTAssertTrue(page.ready)
        var terminated = false
        page.onTermination = { terminated = true }
        page.webViewWebContentProcessDidTerminate(page.view)
        XCTAssertTrue(terminated)
        XCTAssertFalse(page.ready)
        try await page.show("# Recovered", scale: 1.1)
        let title = try await page.view.evaluateJavaScript("document.querySelector('h1').textContent")
        XCTAssertEqual(title as? String, "Recovered")
    }

    @MainActor func testRenderedMarkupExportsToSingleHTMLAndPDF() async throws {
        let page = ReaderPage()
        page.view.frame = CGRect(x: 0, y: 0, width: 390, height: 800)
        let pixel = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        page.image = { path in
            XCTAssertEqual(path, "my picture.png")
            return (pixel, "image/png")
        }
        try await page.show("# My notes\n\n**Read me**\n\n[See more](other.md)\n\n[Public](https://example.org/)\n\n![Sample](my%20picture.png)", scale: 1)
        let htmlFile = try await page.html(named: "My <notes> & more")
        let html = try String(contentsOf: htmlFile.url, encoding: .utf8)
        XCTAssertTrue(html.contains("<strong>Read me</strong>"))
        XCTAssertTrue(html.contains("My &lt;notes> &amp; more"))
        XCTAssertTrue(html.contains("href=\"other.md\""))
        XCTAssertTrue(html.contains("data:image/png;base64,\(pixel.base64EncodedString())"))
        XCTAssertFalse(html.contains("shelf://"))
        XCTAssertTrue(html.contains("default-src 'none'; img-src https: data:; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'"))
        XCTAssertTrue(html.contains("<meta name=\"referrer\" content=\"no-referrer\">"))
        XCTAssertFalse(html.contains("<script"))
        let pdf = try page.pdf(named: "My notes")
        let document = try XCTUnwrap(PDFDocument(url: pdf.url))
        XCTAssertGreaterThan(document.pageCount, 0)
        XCTAssertTrue(document.string?.contains("Read me") == true)
        XCTAssertTrue(document.string?.contains("See more") == true)
        let attachment = XCTAttachment(data: try Data(contentsOf: pdf.url), uniformTypeIdentifier: "com.adobe.pdf")
        attachment.name = "Reader PDF"
        attachment.lifetime = .keepAlways
        add(attachment)
        for index in 0..<document.pageCount {
            for annotation in try XCTUnwrap(document.page(at: index)).annotations {
                let url = annotation.url ?? (annotation.action as? PDFActionURL)?.url
                XCTAssertNotEqual(url?.scheme, "shelf", "Local reader links must not escape to a shared document")
            }
        }
        let link = try await page.view.evaluateJavaScript("document.querySelector('a').getAttribute('href')")
        XCTAssertEqual(link as? String, "shelf://link/other.md", "Printing must leave the on-screen document navigable")
    }

    @MainActor func testOnlyRelativeImageElementsCanRequestExportData() async throws {
        let page = ReaderPage()
        var requested: [String] = []
        page.image = { path in
            requested.append(path)
            switch path {
            case "missing.png": throw URLError(.fileDoesNotExist)
            case "diagram.png": return (Data([1, 2, 3]), "image/png")
            default: XCTFail("Unexpected image requested: \(path)"); throw URLError(.badURL)
            }
        }
        let text = """
        <p title="shelf://image/private.png">shelf://image/not-a-request.png</p>

        <a data-original="shelf://image/another.png" href="relative.md">Relative</a>

        ![First](diagram.png) ![Second](diagram.png) ![Unavailable](missing.png)
        """
        try await page.show(text, scale: 1)
        let file = try await page.html(named: "Notes")
        let html = try String(contentsOf: file.url, encoding: .utf8)
        XCTAssertTrue(requested.contains("diagram.png"))
        XCTAssertTrue(html.contains("title=\"shelf://image/private.png\""))
        XCTAssertTrue(html.contains("shelf://image/not-a-request.png"))
        XCTAssertTrue(html.contains("href=\"relative.md\""))
        XCTAssertEqual(html.components(separatedBy: "data:image/png;base64,AQID").count, 3)
        XCTAssertTrue(html.contains("Unavailable"))
        XCTAssertFalse(html.contains("shelf-export-"))
        XCTAssertFalse(html.contains("data-original="))
    }
}
