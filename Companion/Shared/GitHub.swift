import Foundation

/// A file, folder or repository on GitHub, parsed from a pasted address.
struct GitHubLocation: Hashable, Codable {
    var owner: String
    var repo: String
    var ref: String?
    var path = ""
    var isFile = false

    /// Accepts github.com and raw.githubusercontent.com addresses and "owner/repo".
    static func parse(_ text: String) -> GitHubLocation? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://") {
            let host = text.prefix(while: { $0 != "/" }).lowercased()
            text = ["github.com", "www.github.com", "raw.githubusercontent.com"].contains(host)
                ? "https://" + text : "https://github.com/" + text
        }
        guard let url = URLComponents(string: text.replacingOccurrences(of: " ", with: "%20")),
              ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
              url.user == nil, url.password == nil, url.port == nil,
              let host = url.host?.lowercased() else { return nil }
        var parts = url.path.split(separator: "/").map(String.init)
        guard parts.count >= 2, !parts.contains("."), !parts.contains(".."),
              url.path.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        if parts[1].hasSuffix(".git") { parts[1].removeLast(4) }
        guard parts[0].range(of: #"^[A-Za-z0-9_-]{1,100}$"#, options: .regularExpression) != nil,
              parts[1].range(of: #"^[A-Za-z0-9_.-]{1,100}$"#, options: .regularExpression) != nil,
              parts[1] != ".", parts[1] != ".." else { return nil }
        var location = GitHubLocation(owner: parts[0], repo: parts[1])
        switch host {
        case "raw.githubusercontent.com":
            guard parts.count >= 4 else { return nil }
            var rest = Array(parts.dropFirst(2))
            if rest[0] == "refs", rest[1] == "heads" || rest[1] == "tags" {
                guard rest.count >= 4 else { return nil }
                rest.removeFirst(2)
            }
            location.ref = rest[0]
            location.path = rest.dropFirst().joined(separator: "/")
            location.isFile = true
        case "github.com", "www.github.com":
            if parts.count == 2 { break }
            guard parts.count >= 4, ["blob", "tree", "raw", "edit"].contains(parts[2]),
                  parts[2] == "tree" || parts.count > 4 else { return nil }
            location.ref = parts[3]
            location.path = parts.dropFirst(4).joined(separator: "/")
            location.isFile = parts[2] != "tree" && !location.path.isEmpty
        default:
            return nil
        }
        return location
    }

    func file(_ path: String, ref: String) -> GitHubLocation {
        GitHubLocation(owner: owner, repo: repo, ref: ref, path: path, isFile: true)
    }

    /// Relative images and documents stay within this repository and revision.
    func resolve(_ target: String) -> String {
        var parts = target.hasPrefix("/") ? [] : Array(path.split(separator: "/").dropLast())
        for part in target.split(separator: "/") {
            switch part {
            case ".": continue
            case "..": _ = parts.popLast()
            default: parts.append(part)
            }
        }
        return parts.joined(separator: "/")
    }

    private func escaped(_ path: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "?#%")
        return path.addingPercentEncoding(withAllowedCharacters: allowed) ?? path
    }

    var rawURL: URL? {
        URL(string: "https://raw.githubusercontent.com/\(escaped(owner))/\(escaped(repo))/\(escaped(ref ?? "HEAD"))/\(escaped(path))")
    }

    var treeURL: URL? {
        URL(string: "https://api.github.com/repos/\(escaped(owner))/\(escaped(repo))/git/trees/\(escaped(ref ?? "HEAD"))?recursive=1")
    }
}

enum GitHubError: LocalizedError {
    case badAddress, notFound, rateLimited, notText, tooLarge, incompleteListing, failed(Int)

    /// GitHub couldn't answer just now, which says nothing about the file itself.
    var isTemporary: Bool {
        switch self {
        case .rateLimited, .failed: return true
        default: return false
        }
    }

    var errorDescription: String? {
        switch self {
        case .badAddress: return "That isn’t a GitHub file or repository address."
        case .notFound: return "GitHub couldn’t find that. Private repositories aren’t supported."
        case .rateLimited: return "GitHub is limiting requests from this network. Try again later."
        case .notText: return "That file isn’t text."
        case .tooLarge: return "That file is too large to open."
        case .incompleteListing: return "GitHub returned only part of this repository. Open a file by its address instead."
        case .failed(let status): return "GitHub answered with an error (\(status))."
        }
    }
}

enum GitHubClient {
    static let extensions: Set<String> = ["md", "markdown", "mdown", "mkd"]

    static func get(_ url: URL?, configuration: URLSessionConfiguration = .ephemeral) async throws -> Data {
        guard let url, url.scheme == "https",
              ["api.github.com", "raw.githubusercontent.com"].contains(url.host ?? "")
        else { throw GitHubError.badAddress }
        return try await GitHubDownload.fetch(url, configuration: configuration)
    }

    static func markdownFiles(in location: GitHubLocation) async throws -> [String] {
        try markdownFiles(in: location, data: await get(location.treeURL))
    }

    static func markdownFiles(in location: GitHubLocation, data: Data) throws -> [String] {
        struct Tree: Decodable {
            struct Entry: Decodable { var path: String; var type: String }
            var tree: [Entry]
            var truncated: Bool?
        }
        let tree = try JSONDecoder().decode(Tree.self, from: data)
        guard tree.truncated != true else { throw GitHubError.incompleteListing }
        let prefix = location.path.isEmpty ? "" : location.path + "/"
        return tree.tree.filter {
            $0.type == "blob" && $0.path.hasPrefix(prefix)
                && extensions.contains(($0.path as NSString).pathExtension.lowercased())
        }.map(\.path).sorted {
            let a = $0.components(separatedBy: "/").count, b = $1.components(separatedBy: "/").count
            return a == b ? $0.localizedStandardCompare($1) == .orderedAscending : a < b
        }
    }

    static func text(of location: GitHubLocation) async throws -> String {
        let data = try await get(location.rawURL)
        guard let text = String(data: data, encoding: .utf8) else { throw GitHubError.notText }
        return text
    }
}

/// One transfer per session. URLSession serializes delegate callbacks. Check both the
/// announced length and the bytes actually delivered, including decompressed replies.
private final class GitHubDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private static let limit = 10_000_000
    private var body = Data()
    private var failure: GitHubError?
    private var completion: AsyncThrowingStream<Data, Error>.Continuation?

    static func fetch(_ url: URL, configuration: URLSessionConfiguration) async throws -> Data {
        try Task.checkCancellation()
        let download = GitHubDownload()
        let session = URLSession(configuration: configuration, delegate: download, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        // Install the continuation before starting the transfer. Cancellation while
        // waiting for its one result ends iteration and invalidates the session.
        let result = AsyncThrowingStream<Data, Error> { continuation in
            download.completion = continuation
            session.dataTask(with: URLRequest(url: url, timeoutInterval: 30)).resume()
        }
        for try await data in result {
            try Task.checkCancellation()
            return data
        }
        throw CancellationError()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200:
            if response.expectedContentLength > Self.limit { failure = .tooLarge }
        case 404: failure = .notFound
        case 403, 429: failure = .rateLimited
        case let status: failure = .failed(status)
        }
        completionHandler(failure == nil ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        // GitHub redirects renamed repositories. Requests must stay on GitHub.
        guard let destination = request.url, destination.scheme == "https",
              destination.user == nil, destination.password == nil, destination.port == nil,
              ["api.github.com", "raw.githubusercontent.com"].contains(destination.host ?? "") else {
            failure = .badAddress
            return completionHandler(nil)
        }
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard failure == nil else { return }
        guard data.count <= Self.limit - body.count else {
            failure = .tooLarge
            dataTask.cancel()
            return
        }
        body.append(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        defer { completion = nil }
        if let failure { completion?.finish(throwing: failure) }
        else if let error { completion?.finish(throwing: error) }
        else {
            completion?.yield(body)
            completion?.finish()
        }
    }
}
