package org.markdownshelf.reader

import java.net.HttpURLConnection
import java.net.URI
import java.net.URL
import java.net.URLEncoder
import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException
import org.json.JSONObject

class GitHubException(message: String) : Exception(message)

/** A file, folder or repository on GitHub, parsed from a pasted address. */
data class GitHubLocation(val owner: String, val repo: String, val ref: String? = null, val path: String = "", val isFile: Boolean = false) {
    private fun escaped(text: String) = text.split("/").joinToString("/") { URLEncoder.encode(it, "UTF-8").replace("+", "%20") }

    fun rawUrl(file: String = path) = "https://raw.githubusercontent.com/${escaped(owner)}/${escaped(repo)}/${escaped(ref ?: "HEAD")}/${escaped(file)}"
    val treeUrl get() = "https://api.github.com/repos/${escaped(owner)}/${escaped(repo)}/git/trees/${escaped(ref ?: "HEAD")}?recursive=1"

    fun file(path: String) = copy(ref = ref ?: "HEAD", path = path, isFile = true)

    /** Resolves a relative address in this file, staying inside the repository. */
    fun resolve(target: String): String {
        val parts = if (target.startsWith("/")) mutableListOf() else path.split("/").dropLast(1).toMutableList()
        for (part in target.split("/")) when (part) {
            "", "." -> {}
            ".." -> parts.removeLastOrNull()
            else -> parts += part
        }
        return parts.joinToString("/")
    }

    fun toJson(): JSONObject = JSONObject().put("owner", owner).put("repo", repo).put("ref", ref).put("path", path)

    companion object {
        fun fromJson(json: JSONObject) = GitHubLocation(
            json.getString("owner"), json.getString("repo"), json.optString("ref").ifEmpty { null }, json.getString("path"), true,
        )

        /** Accepts github.com and raw.githubusercontent.com addresses and "owner/repo". */
        fun parse(input: String): GitHubLocation? {
            var text = input.trim().replace(" ", "%20")
            if ("://" !in text) {
                val hosts = listOf("github.com/", "www.github.com/", "raw.githubusercontent.com/")
                text = if (hosts.any(text::startsWith)) "https://$text" else "https://github.com/$text"
            }
            val uri = try { URI(text) } catch (_: Exception) { return null }
            if (uri.scheme != "https" && uri.scheme != "http") return null
            val parts = uri.path.orEmpty().split("/").filter(String::isNotEmpty)
            if (parts.size < 2 || ".." in parts) return null
            val base = GitHubLocation(parts[0], parts[1].removeSuffix(".git"))
            return when (uri.host?.lowercase()) {
                "raw.githubusercontent.com" -> {
                    if (parts.size < 4) return null
                    var rest = parts.drop(2)
                    if (rest.size > 3 && rest[0] == "refs" && (rest[1] == "heads" || rest[1] == "tags")) rest = rest.drop(2)
                    base.copy(ref = rest[0], path = rest.drop(1).joinToString("/"), isFile = true)
                }
                "github.com", "www.github.com" -> {
                    if (parts.size <= 3) return base
                    if (parts[2] !in listOf("blob", "tree", "raw", "edit")) return null
                    val path = parts.drop(4).joinToString("/")
                    base.copy(ref = parts[3], path = path, isFile = parts[2] != "tree" && path.isNotEmpty())
                }
                else -> null
            }
        }
    }
}

/** Blocking calls: use them off the main thread. */
object GitHubClient {
    private const val LIMIT = 10_000_000
    private val extensions = setOf("md", "markdown", "mdown", "mkd")

    fun get(address: String): ByteArray {
        val connection = URL(address).openConnection() as HttpURLConnection
        connection.connectTimeout = 15_000
        connection.readTimeout = 30_000
        try {
            when (val status = connection.responseCode) {
                200 -> {}
                404 -> throw GitHubException("GitHub couldn’t find that. Private repositories aren’t supported.")
                403, 429 -> throw GitHubException("GitHub is limiting requests from this network. Try again later.")
                else -> throw GitHubException("GitHub answered with an error ($status).")
            }
            if (connection.contentLengthLong > LIMIT) throw GitHubException("That file is too large to open.")
            return connection.inputStream.use { it.readBytes() }
        } finally {
            connection.disconnect()
        }
    }

    fun markdownFiles(location: GitHubLocation): List<String> {
        val tree = JSONObject(String(get(location.treeUrl))).getJSONArray("tree")
        val prefix = if (location.path.isEmpty()) "" else location.path + "/"
        return List(tree.length()) { tree.getJSONObject(it) }
            .filter { it.getString("type") == "blob" }.map { it.getString("path") }
            .filter { it.startsWith(prefix) && it.substringAfterLast('.', "").lowercase() in extensions }
            .sortedWith(compareBy({ path -> path.count { it == '/' } }, { it.lowercase() }))
    }

    fun text(location: GitHubLocation): String = try {
        Charsets.UTF_8.newDecoder().decode(ByteBuffer.wrap(get(location.rawUrl()))).toString()
    } catch (_: CharacterCodingException) {
        throw GitHubException("That file isn’t text.")
    }
}
