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
    @State private var loadID = UUID()
    @State private var reload = 0
    @State private var shareTask: Task<Void, Never>?
    @State private var linkTask: Task<Void, Never>?

    private struct Revision: Equatable {
        var stamp: [Double]?
        var reload: Int
    }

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
                    .disabled(document == nil || shareTask != nil)
                }
            }
            .sheet(item: $shared) { ActivityView(file: $0).presentationDetents([.medium, .large]) }
            .alert("Couldn’t complete this action", isPresented: .constant(linkProblem != nil), presenting: linkProblem) { _ in
                Button("OK") { linkProblem = nil }
            } message: { Text($0) }
            .onChange(of: scale) { page.setScale(scale) }
            .refreshable { await load() }
            .task(id: Revision(stamp: library.stamp(source), reload: reload)) {
                page.image = { [library, source] in try await library.image($0, for: source) }
                page.openWeb = { [openURL] in openURL($0) }
                page.onTermination = { [binding = $reload] in binding.wrappedValue += 1 }
                page.openDocument = { [library, source, open, task = $linkTask, problem = $linkProblem] target in
                    task.wrappedValue?.cancel()
                    task.wrappedValue = Task {
                        do {
                            let linked = try await library.linked(target, from: source)
                            if !Task.isCancelled { open(linked) }
                        } catch { if !Task.isCancelled { problem.wrappedValue = error.shelfMessage } }
                    }
                }
                await load()
            }
            .onDisappear {
                shareTask?.cancel()
                linkTask?.cancel()
                page.openDocument = { _ in }
                page.openWeb = { _ in }
                page.onTermination = {}
            }
    }

    private var baseName: String { (source.name as NSString).deletingPathExtension }

    private func load() async {
        let id = UUID()
        loadID = id
        problem = nil
        do {
            if !page.ready, let saved = document ?? library.saved(source) {
                try await page.show(saved.text, scale: scale)
                guard loadID == id, !Task.isCancelled else { return }
                document = saved
            }
            let loaded = try await library.load(source)
            guard loadID == id, !Task.isCancelled else { return }
            if loaded.text != document?.text || !page.ready {
                try await page.show(loaded.text, scale: scale, stay: document != nil)
            }
            guard loadID == id, !Task.isCancelled else { return }
            document = loaded
        } catch is CancellationError {} catch {
            guard loadID == id, !Task.isCancelled else { return }
            document = nil
            problem = error.shelfMessage
        }
    }

    private func share(_ make: @escaping @MainActor () async throws -> SharedFile) {
        guard shareTask == nil else { return }
        shareTask = Task {
            defer { shareTask = nil }
            do {
                let file = try await make()
                if !Task.isCancelled { shared = file }
            } catch { if !Task.isCancelled { linkProblem = error.localizedDescription } }
        }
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
                    page.openWeb = { [openURL] in openURL($0) }
                    let text = ["credits.md", "vendor/LICENSES.md"].compactMap(ReaderPage.bundled)
                    try? await page.show(text.map { String(decoding: $0, as: UTF8.self) }.joined(separator: "\n"), scale: 1)
                }
        }
    }
}

final class SharedFile: Identifiable {
    private static let root = URL.temporaryDirectory.appending(path: "ShelfExports", directoryHint: .isDirectory)
    let url: URL
    var id: URL { url }

    static func discardInterruptedExports() { try? FileManager.default.removeItem(at: root) }

    init(_ data: Data, name: String) throws {
        let folder = Self.root.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = name.replacingOccurrences(of: "/", with: "-")
        url = folder.appending(component: file.isEmpty || file == "." || file == ".." ? "Document" : file)
        do { try data.write(to: url, options: [.atomic, .completeFileProtection]) }
        catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    deinit { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
}

private struct ActivityView: UIViewControllerRepresentable {
    var file: SharedFile
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [file.url], applicationActivities: nil)
        // The activity can still be reading the file as the share sheet disappears.
        controller.completionWithItemsHandler = { [file] _, _, _, _ in withExtendedLifetime(file) {} }
        return controller
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

private struct PageView: UIViewRepresentable {
    var page: ReaderPage
    func makeUIView(context: Context) -> WKWebView { page.view }
    func updateUIView(_ view: WKWebView, context: Context) {}
}

/// WebKit retains the scheme handler. Keep its reference back to the reader weak
/// so closing a document releases its web view, content and callbacks.
@MainActor private final class ReaderSchemeHandler: NSObject, WKURLSchemeHandler {
    weak var page: ReaderPage?
    init(_ page: ReaderPage) { self.page = page }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let page else { return task.didFailWithError(URLError(.cancelled)) }
        page.start(task)
    }
    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) { page?.stop(task) }
}

private final class PaperRenderer: UIPrintPageRenderer {
    override var paperRect: CGRect {
        let metric = Locale.current.measurementSystem == .metric
        return CGRect(x: 0, y: 0, width: metric ? 595 : 612, height: metric ? 842 : 792)
    }
    override var printableRect: CGRect { paperRect.insetBy(dx: 48, dy: 48) }
}

/// The web view that draws a document. Everything it loads goes through this
/// object, which serves the bundled page and the document's own images.
@MainActor final class ReaderPage: NSObject, WKNavigationDelegate {
    private static let start = URL(string: "shelf://app/reader.html")!
    private static let assets = "shelf://image/"
    private static let links = "shelf://link/"

    var image: (String) async throws -> (data: Data, mime: String) = { _ in throw ShelfError.closed }
    var openWeb: (URL) -> Void = { _ in }
    var openDocument: (String) -> Void = { _ in }
    var onTermination: () -> Void = {}

    private(set) lazy var view: WKWebView = {
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(ReaderSchemeHandler(self), forURLScheme: "shelf")
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = self
        view.isOpaque = false
        view.backgroundColor = .clear
        return view
    }()
    private var loading: [CheckedContinuation<Void, Error>] = []
    private(set) var ready = false
    private var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]

    func show(_ text: String, scale: Double, stay: Bool = false) async throws {
        if !ready {
            try await withCheckedThrowingContinuation { done in
                loading.append(done)
                if loading.count == 1, view.load(URLRequest(url: Self.start)) == nil { fail(URLError(.cannotLoadFromNetwork)) }
            }
        }
        try Task.checkCancellation()
        _ = try await view.callAsyncJavaScript("return showMarkdown(text, { assets, links, scale, stay })",
                                               arguments: ["text": text, "assets": Self.assets, "links": Self.links, "scale": scale, "stay": stay], contentWorld: .page)
    }

    func setScale(_ scale: Double) { view.evaluateJavaScript("setScale(\(scale))") }

    // MARK: Sharing

    func pdf(named name: String) throws -> SharedFile {
        let renderer = PaperRenderer()
        renderer.addPrintFormatter(view.viewPrintFormatter(), startingAtPageAt: 0)
        let data = NSMutableData()
        UIGraphicsBeginPDFContextToData(data, renderer.paperRect, nil)
        renderer.prepare(forDrawingPages: NSRange(location: 0, length: renderer.numberOfPages))
        for number in 0 ..< renderer.numberOfPages {
            UIGraphicsBeginPDFPage()
            renderer.drawPage(at: number, in: UIGraphicsGetPDFContextBounds())
        }
        UIGraphicsEndPDFContext()
        guard renderer.numberOfPages > 0 else { throw CocoaError(.fileWriteUnknown) }
        return try SharedFile(data as Data, name: name + ".pdf")
    }

    /// One file with the styles and local images inside it.
    func html(named name: String) async throws -> SharedFile {
        // Only the renderer knows which relative images came from the document.
        // Never fetch private-scheme URLs found in code examples or other attributes.
        let marker = "shelf-export-\(UUID().uuidString)-"
        let export = try await view.callAsyncJavaScript("return exportedDocument(marker)",
                                                        arguments: ["marker": marker], contentWorld: .page)
        guard let content = export as? [String: Any], let body = content["body"] as? String,
              let sources = content["sources"] as? [String] else { throw CocoaError(.fileWriteUnknown) }
        let styles = ["vendor/highlight.css", "reader.css"].compactMap { Self.bundled($0) }.map { String(decoding: $0, as: UTF8.self) }
        let title = name.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
        let header = """
        <!DOCTYPE html>
        <html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src https: data:; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'">
        <meta name="referrer" content="no-referrer">
        <title>\(title)</title><style>\(styles.joined(separator: "\n"))</style></head>
        <body><main>
        """
        var data = Data(header.utf8)
        let parts = body.components(separatedBy: " src=\"\(marker)")
        data.append(contentsOf: parts[0].utf8)
        var attributes: [Int: Data] = [:]
        for part in parts.dropFirst() {
            try Task.checkCancellation()
            guard let end = part.firstIndex(of: "\""), let index = Int(part[..<end]), sources.indices.contains(index)
            else { throw CocoaError(.fileWriteUnknown) }
            // Strip the source and leave the descriptive alt text if the image is unavailable.
            if attributes[index] == nil {
                if let picture = try? await image(sources[index]), SavedFiles.isImage(picture.mime) {
                    attributes[index] = Data(" src=\"data:\(picture.mime);base64,".utf8) + picture.data.base64EncodedData() + Data([34])
                } else { attributes[index] = Data() }
            }
            if let attribute = attributes[index] {
                guard data.count + attribute.count <= 64 * 1024 * 1024 else { throw ExportTooLarge() }
                data.append(attribute)
            }
            data.append(contentsOf: part[part.index(after: end)...].utf8)
        }
        try Task.checkCancellation()
        data.append(contentsOf: "</main></body></html>".utf8)
        return try SharedFile(data, name: name + ".html")
    }

    private struct ExportTooLarge: LocalizedError {
        var errorDescription: String? { "The embedded images make this web page too large. Try sharing the Markdown file." }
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

    fileprivate func start(_ task: WKURLSchemeTask) {
        guard let url = task.request.url else { return task.didFailWithError(URLError(.badURL)) }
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

    fileprivate func stop(_ task: WKURLSchemeTask) {
        tasks.removeValue(forKey: ObjectIdentifier(task))?.cancel()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        ready = true
        loading.forEach { $0.resume() }
        loading.removeAll()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { fail(error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { fail(error) }

    private func fail(_ error: Error) {
        ready = false
        loading.forEach { $0.resume(throwing: error) }
        loading.removeAll()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        let wasReady = ready
        fail(URLError(.networkConnectionLost))
        if wasReady { onTermination() }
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
