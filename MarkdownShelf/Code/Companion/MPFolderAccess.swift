import Cocoa

/// Remembers folders the user has opened or allowed. In a sandboxed build it
/// holds security-scoped bookmarks so access survives a relaunch.
@objc(MPFolderAccess) final class FolderAccess: NSObject {
    @objc(sharedAccess) static let shared = FolderAccess()

    private struct Folder: Codable {
        var path: String
        var bookmark: Data?
        var project: Bool
    }

    private static let key = "MPRememberedFolders"
    private static let limit = 40
    private let sandboxed = ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil
    private var folders: [Folder] = []
    private var declined: Set<String> = []
    private var scoped: [String: URL] = [:]

    private override init() {
        super.init()
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode([Folder].self, from: data) {
            folders = saved
        }
        if sandboxed { folders = folders.compactMap(restore) }
    }

    private func restore(_ folder: Folder) -> Folder? {
        guard let bookmark = folder.bookmark else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark, options: .withSecurityScope,
                                 relativeTo: nil, bookmarkDataIsStale: &stale) else { return folder }
        guard url.startAccessingSecurityScopedResource() else { return folder }
        var updated = folder
        updated.path = url.path
        scoped[url.path] = url
        if stale, let fresh = try? url.bookmarkData(options: .withSecurityScope) { updated.bookmark = fresh }
        return updated
    }

    private func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(folders), forKey: Self.key)
    }

    /// Project folders, most recently opened first.
    @objc var projectFolders: [URL] {
        folders.filter { $0.project && FileManager.default.fileExists(atPath: $0.path) }
            .map { URL(fileURLWithPath: $0.path, isDirectory: true) }
    }

    @objc(rememberFolder:asProject:) func remember(_ url: URL, asProject project: Bool) {
        let path = url.standardizedFileURL.path
        let old = folders.first { $0.path == path }
        let bookmark = sandboxed ? try? url.bookmarkData(options: .withSecurityScope) : nil
        folders.removeAll { $0.path == path }
        folders.insert(Folder(path: path, bookmark: bookmark ?? old?.bookmark,
                              project: project || old?.project == true), at: 0)
        folders = Array(folders.prefix(Self.limit))
        save()
    }

    @objc(forgetProjectFolder:) func forgetProject(_ url: URL) {
        let path = url.standardizedFileURL.path
        for i in folders.indices where folders[i].path == path { folders[i].project = false }
        if !sandboxed { folders.removeAll { !$0.project } }
        save()
    }

    /// YES when the sandbox, rather than a missing file, is what stops a read.
    @objc(isBlockedPath:) func isBlocked(_ path: String) -> Bool {
        guard sandboxed, access(path, R_OK) != 0 else { return false }
        return errno == EPERM || errno == EACCES
    }

    /// Asks once per session for the folder that holds `paths`, then calls back
    /// on the main thread only when access was granted.
    @objc(requestAccessToPaths:documentURL:window:userInitiated:granted:)
    func request(paths: Set<String>, documentURL: URL?, window: NSWindow?, userInitiated: Bool,
                 granted: @escaping () -> Void) {
        let blocked = paths.filter(isBlocked)
        guard !blocked.isEmpty, let window = window, window.attachedSheet == nil else { return }
        let folder = Self.commonFolder(of: blocked, startingAt: documentURL?.deletingLastPathComponent())
        guard userInitiated || !declined.contains(folder.path) else { return }

        let alert = NSAlert()
        alert.messageText = userInitiated
            ? "Allow access to “\(folder.lastPathComponent)” to open this link?"
            : "Show images from “\(folder.lastPathComponent)”?"
        alert.informativeText = "macOS only lets this app read the files you choose. Allow the folder once and it is remembered."
        alert.addButton(withTitle: "Choose Folder…")
        alert.addButton(withTitle: "Not Now")
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else {
                self.declined.insert(folder.path)
                return
            }
            alert.window.orderOut(nil)
            let panel = NSOpenPanel()
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.directoryURL = folder
            panel.prompt = "Allow"
            panel.message = "Choose “\(folder.lastPathComponent)” to allow access to it."
            panel.beginSheetModal(for: window) { result in
                guard result == .OK, let url = panel.url else { return }
                self.remember(url, asProject: false)
                granted()
            }
        }
    }

    static func commonFolder(of paths: Set<String>, startingAt start: URL?) -> URL {
        var folder = (start ?? URL(fileURLWithPath: paths.sorted()[0]).deletingLastPathComponent()).standardizedFileURL
        func contains(_ path: String) -> Bool {
            let root = folder.path == "/" ? "/" : folder.path + "/"
            return URL(fileURLWithPath: path).standardizedFileURL.path.hasPrefix(root)
        }
        while folder.path != "/", !paths.allSatisfy(contains) { folder.deleteLastPathComponent() }
        return folder
    }
}
