import SwiftUI

@objc(MPGitHubOpener) final class GitHubOpener: NSObject {
    @objc(sharedOpener) static let shared = GitHubOpener()
    private var window: NSWindow?

    @objc func showWindow() {
        if window == nil {
            let controller = NSHostingController(rootView: GitHubView { [weak self] in self?.window?.close() })
            let window = NSWindow(contentViewController: controller)
            window.title = "Open from GitHub"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        window?.makeKeyAndOrderFront(nil)
    }

    @MainActor static func open(_ location: GitHubLocation) async throws {
        let text = try await GitHubClient.text(of: location)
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
    var close: () -> Void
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
                TextField("Address", text: $address, prompt: Text(verbatim: "owner/repo or https://github.com/…")).onSubmit(find)
                Button("Find", action: find).disabled(busy || address.isEmpty)
            }
            if !files.isEmpty {
                List(files, id: \.self, selection: $selection) { Text($0) }.frame(height: 220)
            }
            HStack {
                if busy { ProgressView().controlSize(.small) }
                if let message = message { Text(message).foregroundColor(.secondary) }
                Spacer()
                Button("Cancel", action: close).keyboardShortcut(.cancelAction)
                if !files.isEmpty {
                    Button("Open") { openSelection() }.disabled(selection == nil || busy)
                }
            }
        }
        .padding(20)
        .frame(width: 520)
    }

    private func find() {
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
                close()
            } else {
                files = try await GitHubClient.markdownFiles(in: parsed)
                selection = files.first
                message = files.isEmpty ? "There are no Markdown files there." : nil
            }
        }
    }

    private func openSelection() {
        guard let location = location, let path = selection else { return }
        run {
            try await GitHubOpener.open(location.file(path, ref: location.ref ?? "HEAD"))
            close()
        }
    }

    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        busy = true
        message = nil
        Task { @MainActor in
            do { try await work() } catch { message = error.localizedDescription }
            busy = false
        }
    }
}
