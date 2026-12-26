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
            text = text.hasPrefix("github.com/") || text.hasPrefix("www.github.com/")
                || text.hasPrefix("raw.githubusercontent.com/") ? "https://" + text : "https://github.com/" + text
        }
        guard let url = URL(string: text), url.scheme == "https" || url.scheme == "http",
              let host = url.host?.lowercased() else { return nil }
        var parts = url.path.split(separator: "/").map(String.init)
        guard parts.count >= 2, !parts.contains("..") else { return nil }
        if parts[1].hasSuffix(".git") { parts[1].removeLast(4) }
        var location = GitHubLocation(owner: parts[0], repo: parts[1])
        switch host {
        case "raw.githubusercontent.com":
            guard parts.count >= 4 else { return nil }
            var rest = Array(parts.dropFirst(2))
            if rest.count > 3, rest[0] == "refs", rest[1] == "heads" || rest[1] == "tags" { rest.removeFirst(2) }
            location.ref = rest[0]
            location.path = rest.dropFirst().joined(separator: "/")
            location.isFile = true
        case "github.com", "www.github.com":
            guard parts.count > 3 else { break }
            guard ["blob", "tree", "raw", "edit"].contains(parts[2]) else { return nil }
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
    case badAddress, notFound, rateLimited, notText, tooLarge, failed(Int)

    var errorDescription: String? {
        switch self {
        case .badAddress: return "That isn’t a GitHub file or repository address."
        case .notFound: return "GitHub couldn’t find that. Private repositories aren’t supported."
        case .rateLimited: return "GitHub is limiting requests from this network. Try again later."
        case .notText: return "That file isn’t text."
        case .tooLarge: return "That file is too large to open."
        case .failed(let status): return "GitHub answered with an error (\(status))."
        }
    }
}

enum GitHubClient {
    static let extensions: Set<String> = ["md", "markdown", "mdown", "mkd"]

    private static func get(_ url: URL?) async throws -> Data {
        guard let url = url else { throw GitHubError.badAddress }
        let (data, response) = try await URLSession.shared.data(from: url)
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200: return data
        case 404: throw GitHubError.notFound
        case 403, 429: throw GitHubError.rateLimited
        case let status: throw GitHubError.failed(status)
        }
    }

    static func markdownFiles(in location: GitHubLocation) async throws -> [String] {
        struct Tree: Decodable {
            struct Entry: Decodable { var path: String; var type: String }
            var tree: [Entry]
        }
        let tree = try JSONDecoder().decode(Tree.self, from: try await get(location.treeURL))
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
        guard data.count < 10_000_000 else { throw GitHubError.tooLarge }
        guard let text = String(data: data, encoding: .utf8) else { throw GitHubError.notText }
        return text
    }
}
