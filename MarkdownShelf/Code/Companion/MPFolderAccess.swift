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
    #if MP_APP_STORE
    private static let runningInSandbox = true
    #else
    private static let runningInSandbox = ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil
    #endif
    private let sandboxed: Bool
    private let defaults: UserDefaults
    private var folders: [Folder] = []
    private var declined: Set<String> = []
    private var scoped: [String: URL] = [:]
    private var unavailable: Set<String> = []

    init(defaults: UserDefaults = .standard, sandboxed: Bool = FolderAccess.runningInSandbox) {
        self.defaults = defaults
        self.sandboxed = sandboxed
        super.init()
        if let data = defaults.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode([Folder].self, from: data) {
            folders = Array(saved.prefix(Self.limit))
        }
        if sandboxed {
            folders = folders.compactMap(restore)
            save()
        }
    }

    deinit { scoped.values.forEach { $0.stopAccessingSecurityScopedResource() } }

    private func restore(_ folder: Folder) -> Folder? {
        guard let bookmark = folder.bookmark else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope, .withoutUI, .withoutMounting],
                                 relativeTo: nil, bookmarkDataIsStale: &stale),
              url.startAccessingSecurityScopedResource() else {
            // Keep the bookmark for removable volumes. Never substitute an unverified
            // folder that happens to exist at the old path.
            unavailable.insert(folder.path)
            return folder
        }
        var updated = folder
        updated.path = url.standardizedFileURL.path
        scoped.updateValue(url, forKey: updated.path)?.stopAccessingSecurityScopedResource()
        if stale, let fresh = try? url.bookmarkData(options: .withSecurityScope) { updated.bookmark = fresh }
        return updated
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(folders) else { return }
        defaults.set(data, forKey: Self.key)
    }

    /// Project folders, most recently opened first.
    @objc var projectFolders: [URL] {
        folders.compactMap { folder in
            var directory: ObjCBool = false
            guard folder.project, !unavailable.contains(folder.path),
                  FileManager.default.fileExists(atPath: folder.path, isDirectory: &directory), directory.boolValue
            else { return nil }
            return scoped[folder.path] ?? URL(fileURLWithPath: folder.path, isDirectory: true)
        }
    }

    @objc(rememberFolder:asProject:) func remember(_ url: URL, asProject project: Bool) {
        let path = url.standardizedFileURL.path
        unavailable.remove(path)
        declined.remove(path)
        let old = folders.first { $0.path == path }
        let bookmark = sandboxed ? try? url.bookmarkData(options: .withSecurityScope) : nil
        folders.removeAll { $0.path == path }
        folders.insert(Folder(path: path, bookmark: bookmark ?? old?.bookmark,
                              project: project || old?.project == true), at: 0)
        while folders.count > Self.limit {
            let path = folders.removeLast().path
            scoped.removeValue(forKey: path)?.stopAccessingSecurityScopedResource()
            unavailable.remove(path)
        }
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
        guard let folder = Self.requestedFolder(for: blocked, documentURL: documentURL),
              let window = window, window.attachedSheet == nil else { return }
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
                guard result == .OK, let url = panel.url else {
                    self.declined.insert(folder.path)
                    return
                }
                self.remember(url, asProject: false)
                granted()
            }
        }
    }

    /// Do not suggest access to the entire home folder or disk just because the
    /// document and one of its images live in different directories.
    static func requestedFolder(for paths: Set<String>, documentURL: URL?) -> URL? {
        guard let first = paths.min() else { return nil }
        let folder = documentURL?.deletingLastPathComponent().standardizedFileURL
        if let folder = folder, paths.allSatisfy({
            URL(fileURLWithPath: $0).standardizedFileURL.path.hasPrefix(folder.path + "/")
        }) { return folder }
        return URL(fileURLWithPath: first).standardizedFileURL.deletingLastPathComponent()
    }
}
