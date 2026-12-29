import SwiftUI

@objc(MPGitHubOpener) final class GitHubOpener: NSObject, NSWindowDelegate {
    @objc(sharedOpener) static let shared = GitHubOpener()
    private var window: NSWindow?
    private var request: Task<Void, Never>?

    @objc func showWindow() {
        if window == nil {
            let controller = NSHostingController(rootView: GitHubView(opener: self))
            let window = NSWindow(contentViewController: controller)
            window.title = "Open from GitHub"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            self.window = window
        }
        window?.makeKeyAndOrderFront(nil)
    }

    func close() { window?.close() }

    func windowWillClose(_ notification: Notification) {
        request?.cancel()
        request = nil
        window = nil
    }

    func perform(_ work: @escaping @MainActor () async -> Void) {
        request?.cancel()
        request = Task { @MainActor in
            guard !Task.isCancelled else { return }
            await work()
        }
    }

    @MainActor static func open(_ location: GitHubLocation) async throws {
        let text = try await GitHubClient.text(of: location)
        try Task.checkCancellation()
        guard let document = try NSDocumentController.shared.openUntitledDocumentAndDisplay(true) as? MPDocument
        else { return }
        document.displayName = (location.path as NSString).lastPathComponent
        document.remoteBaseURL = location.rawURL?.deletingLastPathComponent()
        document.markdown = text.replacingOccurrences(of: "\r\n", with: "\n")
    }

    /// Points relative image addresses in rendered HTML at the file's GitHub folder.
    @objc(HTML:resolvingImagesAgainstURL:) static func html(_ html: String, resolvingImagesAgainst base: URL) -> String {
        guard let regex = try? NSRegularExpression(pattern: "(<img\\b[^>]*?\\bsrc=\")([^\"]+)(\")", options: .caseInsensitive)
        else { return html }
        let source = html as NSString
        var result = "", last = 0
        for match in regex.matches(in: html, range: NSRange(location: 0, length: source.length)) {
            let range = match.range(at: 2)
            let address = source.substring(with: range).replacingOccurrences(of: "&amp;", with: "&")
            guard URL(string: address)?.scheme == nil, !address.hasPrefix("//"),
                  let full = URL(string: address, relativeTo: base)?.absoluteString else { continue }
            result += source.substring(with: NSRange(location: last, length: range.location - last))
            result += full.replacingOccurrences(of: "&", with: "&amp;")
            last = NSMaxRange(range)
        }
        return result + source.substring(from: last)
    }
}

private struct GitHubView: View {
    let opener: GitHubOpener
    @State private var address = ""
    @State private var location: GitHubLocation?
    @State private var files: [String] = []
    @State private var selection: String?
    @State private var message: String?
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Paste the address of a Markdown file, a folder or a public repository.")
            HStack {
                TextField("Address", text: $address, prompt: Text(verbatim: "owner/repo or https://github.com/…"))
                    .onSubmit(find).disabled(busy)
                    .onChange(of: address) { _ in
                        location = nil
                        files = []
                        selection = nil
                        message = nil
                    }
                Button("Find", action: find).disabled(busy || address.isEmpty)
            }
            if !files.isEmpty {
                List(files, id: \.self, selection: $selection) { Text($0) }.frame(height: 220).disabled(busy)
            }
            HStack {
                if busy { ProgressView().controlSize(.small) }
                if let message = message { Text(message).foregroundColor(.secondary) }
                Spacer()
                Button("Cancel", action: opener.close).keyboardShortcut(.cancelAction)
                if !files.isEmpty {
                    Button("Open") { openSelection() }.disabled(selection == nil || busy)
                }
            }
        }
        .padding(20)
        .frame(width: 520)
    }

    private func find() {
        guard !busy else { return }
        files = []
        selection = nil
        guard let parsed = GitHubLocation.parse(address) else {
            message = GitHubError.badAddress.errorDescription
            return
        }
        location = parsed
        run {
            if parsed.isFile {
                try await GitHubOpener.open(parsed)
                opener.close()
            } else {
                let result = try await GitHubClient.markdownFiles(in: parsed)
                try Task.checkCancellation()
                files = result
                selection = files.first
                message = files.isEmpty ? "There are no Markdown files there." : nil
            }
        }
    }

    private func openSelection() {
        guard let location = location, let path = selection else { return }
        run {
            try await GitHubOpener.open(location.file(path, ref: location.ref ?? "HEAD"))
            opener.close()
        }
    }

    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        busy = true
        message = nil
        opener.perform {
            do { try await work() } catch {
                if !Task.isCancelled { message = error.localizedDescription }
            }
            busy = false
        }
    }
}
