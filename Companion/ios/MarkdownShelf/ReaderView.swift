import SwiftUI
import WebKit

struct ReaderView: View {
    @Environment(Library.self) private var library
    @Environment(\.openURL) private var openURL
    @AppStorage("textScale") private var scale = 1.0
    var source: DocumentSource
    var open: (DocumentSource) -> Void
    @State private var page = ReaderPage()
    @State private var document: LoadedDocument?
    @State private var problem: String?
    @State private var linkProblem: String?
    @State private var shared: SharedFile?

    var body: some View {
        PageView(page: page)
            .ignoresSafeArea(edges: .bottom)
            .opacity(document == nil ? 0 : 1)
            .overlay {
                if let problem {
                    ContentUnavailableView {
                        Label("Couldn’t open this file", systemImage: "doc.text")
                    } description: { Text(problem) } actions: { Button("Try Again") { Task { await load() } } }
                } else if document == nil { ProgressView() }
            }
            .safeAreaInset(edge: .top) {
                if document?.isSavedCopy == true {
                    Text("Showing the copy saved on this device").font(.footnote).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity).padding(.vertical, 6).background(.bar)
                }
            }
            .navigationTitle(source.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup {
                    Menu("Text Size", systemImage: "textformat.size") {
                        Button("Larger", systemImage: "plus") { scale = min(2, scale + 0.1) }.disabled(scale >= 2)
                        Button("Smaller", systemImage: "minus") { scale = max(0.7, scale - 0.1) }.disabled(scale <= 0.7)
                        Button("Reset") { scale = 1 }.disabled(scale == 1)
                    }
                    .menuActionDismissBehavior(.disabled)
                    Menu("Share", systemImage: "square.and.arrow.up") {
                        Button("PDF", systemImage: "doc.richtext") { share { try page.pdf(named: baseName) } }
                        Button("Web Page", systemImage: "globe") { share { try await page.html(named: baseName) } }
                        Button("Markdown", systemImage: "doc.plaintext") {
                            share { try SharedFile(Data((document?.text ?? "").utf8), name: baseName + ".md") }
                        }
                    }
                    .disabled(document == nil)
                }
            }
            .sheet(item: $shared) { ActivityView(url: $0.url).presentationDetents([.medium, .large]) }
            .alert("Couldn’t open the link", isPresented: .constant(linkProblem != nil), presenting: linkProblem) { _ in
                Button("OK") { linkProblem = nil }
            } message: { Text($0) }
            .onChange(of: scale) { page.setScale(scale) }
            .onChange(of: library.stamp(source)) { Task { await load() } }
            .refreshable { await load() }
            .task {
                page.image = { [library, source] in try await library.image($0, for: source) }
                page.openWeb = { openURL($0) }
                page.openDocument = { target in
                    Task {
                        do { open(try await library.linked(target, from: source)) } catch { linkProblem = error.shelfMessage }
                    }
                }
                if document == nil { await load() }
            }
    }

    private var baseName: String { (source.name as NSString).deletingPathExtension }

    private func load() async {
        let updating = document != nil
        problem = nil
        do {
            if document == nil, let saved = library.saved(source) {
                try await page.show(saved.text, scale: scale)
                document = saved
            }
            let loaded = try await library.load(source)
            if loaded.text != document?.text { try await page.show(loaded.text, scale: scale, stay: document != nil) }
            document = loaded
        } catch is CancellationError {} catch {
            if updating { return } // Keep showing what is already on screen.
            document = nil
            problem = error.shelfMessage
        }
    }

    private func share(_ make: @escaping @MainActor () async throws -> SharedFile) {
        Task { do { shared = try await make() } catch { linkProblem = error.localizedDescription } }
    }
}

/// The projects this app is built on, and their licenses.
struct CreditsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var page = ReaderPage()

    var body: some View {
        NavigationStack {
            PageView(page: page)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle("Credits")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
                .task {
                    page.openWeb = { openURL($0) }
                    let text = ["credits.md", "vendor/LICENSES.md"].compactMap(ReaderPage.bundled)
                    try? await page.show(text.map { String(decoding: $0, as: UTF8.self) }.joined(separator: "\n"), scale: 1)
                }
        }
    }
}

struct SharedFile: Identifiable {
    var url: URL
    var id: URL { url }

    init(_ data: Data, name: String) throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        url = folder.appending(path: name.replacingOccurrences(of: "/", with: "-"))
        try data.write(to: url)
    }
}

private struct ActivityView: UIViewControllerRepresentable {
    var url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController { .init(activityItems: [url], applicationActivities: nil) }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

private struct PageView: UIViewRepresentable {
    var page: ReaderPage
    func makeUIView(context: Context) -> WKWebView { page.view }
    func updateUIView(_ view: WKWebView, context: Context) {}
}

/// The web view that draws a document. Everything it loads goes through this
/// object, which serves the bundled page and the document's own images.
@MainActor final class ReaderPage: NSObject, WKNavigationDelegate, WKURLSchemeHandler {
    private static let start = URL(string: "shelf://app/reader.html")!
    private static let assets = "shelf://image/"
    private static let links = "shelf://link/"

    var image: (String) async throws -> (data: Data, mime: String) = { _ in throw ShelfError.closed }
    var openWeb: (URL) -> Void = { _ in }
    var openDocument: (String) -> Void = { _ in }

    private(set) lazy var view: WKWebView = {
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(self, forURLScheme: "shelf")
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = self
        view.isOpaque = false
        view.backgroundColor = .clear
        return view
    }()
    private var loading: CheckedContinuation<Void, Error>?
    private var ready = false
    private var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]

    func show(_ text: String, scale: Double, stay: Bool = false) async throws {
        if !ready {
            try await withCheckedThrowingContinuation { done in
                loading = done
                view.load(URLRequest(url: Self.start))
            }
            ready = true
        }
        _ = try await view.callAsyncJavaScript("return showMarkdown(text, { assets, links, scale, stay })",
                                               arguments: ["text": text, "assets": Self.assets, "links": Self.links, "scale": scale, "stay": stay], contentWorld: .page)
    }

    func setScale(_ scale: Double) { view.evaluateJavaScript("setScale(\(scale))") }

    // MARK: Sharing

    func pdf(named name: String) throws -> SharedFile {
        let renderer = UIPrintPageRenderer()
        renderer.addPrintFormatter(view.viewPrintFormatter(), startingAtPageAt: 0)
        let metric = Locale.current.measurementSystem == .metric
        let paper = CGRect(x: 0, y: 0, width: metric ? 595 : 612, height: metric ? 842 : 792)
        renderer.setValue(paper, forKey: "paperRect")
        renderer.setValue(paper.insetBy(dx: 48, dy: 48), forKey: "printableRect")
        let data = NSMutableData()
        UIGraphicsBeginPDFContextToData(data, paper, nil)
        renderer.prepare(forDrawingPages: NSRange(location: 0, length: renderer.numberOfPages))
        for number in 0 ..< renderer.numberOfPages {
            UIGraphicsBeginPDFPage()
            renderer.drawPage(at: number, in: UIGraphicsGetPDFContextBounds())
        }
        UIGraphicsEndPDFContext()
        return try SharedFile(data as Data, name: name + ".pdf")
    }

    /// One file with the styles and local images inside it.
    func html(named name: String) async throws -> SharedFile {
        var body = try await view.evaluateJavaScript("exportedBody()") as? String ?? ""
        for match in Set(body.matches(of: /shelf:\/\/image\/([^"]+)/).map { String($0.1) }) {
            guard let path = match.removingPercentEncoding, let picture = try? await image(path) else { continue }
            body = body.replacingOccurrences(of: "\"\(Self.assets)\(match)\"",
                                             with: "\"data:\(picture.mime);base64,\(picture.data.base64EncodedString())\"")
        }
        let styles = ["vendor/highlight.css", "reader.css"].compactMap { Self.bundled($0) }.map { String(decoding: $0, as: UTF8.self) }
        let title = name.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
        let page = """
        <!DOCTYPE html>
        <html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(title)</title><style>\(styles.joined(separator: "\n"))</style></head>
        <body><main>\(body)</main></body></html>
        """
        return try SharedFile(Data(page.utf8), name: name + ".html")
    }

    // MARK: Loading

    fileprivate static func bundled(_ path: String) -> Data? {
        guard !path.contains(".."), let root = Bundle.main.url(forResource: "web", withExtension: nil) else { return nil }
        return try? Data(contentsOf: root.appending(path: path))
    }

    private static func path(in url: URL, after prefix: String) -> String? {
        let address = url.absoluteString
        guard address.hasPrefix(prefix) else { return nil }
        return String(address.dropFirst(prefix.count)).removingPercentEncoding
    }

    private static func mime(_ path: String) -> String {
        switch (path as NSString).pathExtension {
        case "html": return "text/html"
        case "css": return "text/css"
        case "js": return "text/javascript"
        default: return "application/octet-stream"
        }
    }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url else { return }
        let key = ObjectIdentifier(task)
        tasks[key] = Task { [weak self] in
            var result: (data: Data, mime: String)?
            if url.host() == "app" {
                let path = String(url.path.dropFirst())
                result = Self.bundled(path).map { ($0, Self.mime(path)) }
            } else if let path = Self.path(in: url, after: Self.assets) {
                result = try? await self?.image(path)
            }
            guard let self, self.tasks.removeValue(forKey: key) != nil else { return }
            guard let result, let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [
                "Content-Type": result.mime, "Content-Length": "\(result.data.count)",
            ]) else { return task.didFailWithError(URLError(.fileDoesNotExist)) }
            task.didReceive(response)
            task.didReceive(result.data)
            task.didFinish()
        }
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {
        tasks.removeValue(forKey: ObjectIdentifier(task))?.cancel()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loading?.resume()
        loading = nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { fail(error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { fail(error) }

    private func fail(_ error: Error) {
        loading?.resume(throwing: error)
        loading = nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url else { return .cancel }
        if action.navigationType == .other && url == Self.start { return .allow }
        guard action.navigationType == .linkActivated else { return .cancel }
        if let path = Self.path(in: url, after: Self.links) {
            openDocument(path)
        } else if ["http", "https", "mailto", "tel"].contains(url.scheme ?? "") {
            openWeb(url)
        }
        return .cancel
    }
}
