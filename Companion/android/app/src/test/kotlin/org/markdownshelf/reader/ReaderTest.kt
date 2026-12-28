package org.markdownshelf.reader

import java.io.File
import java.io.ByteArrayInputStream
import java.nio.file.Files
import java.math.BigInteger
import java.security.AlgorithmParameters
import java.security.KeyFactory
import java.security.spec.ECGenParameterSpec
import java.security.spec.ECParameterSpec
import java.security.spec.ECPrivateKeySpec
import java.util.Base64
import kotlinx.coroutines.runBlocking
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class ReaderTest {
    @Test fun gitHubOutagesKeepTheSavedCopy() {
        assertNull(GitHubClient.problem(200))
        for (status in listOf(403, 429, 500, 503)) assertTrue(allowsSavedDocument(GitHubClient.problem(status)!!))
        assertTrue(allowsSavedDocument(java.io.IOException()))
        assertFalse(allowsSavedDocument(GitHubClient.problem(404)!!))
        assertFalse(allowsSavedDocument(GitHubException("That file isn’t text.")))
    }

    private val pairing = ShelfPairing("ab-12", "Mac", listOf("10.0.0.2"), 47391, "00".repeat(16),
        Base64.getUrlEncoder().withoutPadding().encodeToString(ByteArray(32)))

    private fun code(data: JSONObject) =
        "mdshelf://pair?d=" + Base64.getUrlEncoder().withoutPadding().encodeToString(data.toString().toByteArray())

    /** The Mac app's tests write and check the same values. */
    @Test fun matchesTheMac() {
        val (hello, reply, request, answer) = File("../../Shared/known-answer.txt").readLines().map { it.hexToBytes() }
        val curve = AlgorithmParameters.getInstance("EC").apply { init(ECGenParameterSpec("secp256r1")) }
            .getParameterSpec(ECParameterSpec::class.java)
        val key = KeyFactory.getInstance("EC").generatePrivate(ECPrivateKeySpec(BigInteger(1, ByteArray(32) { 1 }), curve))
        val session = ShelfSession.client(hello, reply, key, ByteArray(32) { 7 })
        assertArrayEquals(request, session.seal(ShelfMessage(JSONObject(mapOf("op" to "recents")))))
        val altered = answer.copyOfRange(4, answer.size).also { it[2] = (it[2] + 1).toByte() }
        assertThrows(ShelfException.BadFrame::class.java) { session.open(altered) }
        assertEquals("# Hi", String(session.open(answer.copyOfRange(4, answer.size)).body))
    }

    @Test fun helloHasAFixedLength() = repeat(200) {
        assertEquals(85, ShelfSession.clientHello(ByteArray(16), ShelfSession.newKey()).size)
    }

    @Test fun pairingCodes() {
        val valid = code(pairing.toJson())
        assertEquals(pairing, ShelfPairing.parse(" $valid\n"))
        assertEquals(emptyList<String>(), ShelfPairing.parse(code(pairing.copy(hosts = emptyList()).toJson())).hosts)
        for (bad in listOf("", "https://pair?d=aa", "mdshelf://pair", "mdshelf://pair?d=!!",
                "$valid&d=x", "$valid#fragment", valid.replace("pair?", "pair/path?"), code(pairing.toJson().put("extra", "x".repeat(4096))))) {
            assertThrows(bad, ShelfException.BadPairingCode::class.java) { ShelfPairing.parse(bad) }
        }
    }

    @Test fun rejectInvalidPairingMetadata() {
        val invalid = mapOf(
            "sid" to listOf("../x", "", "GitHub", "a".repeat(64), "a\n", 123),
            "name" to listOf(" ", "\u0000Mac", "🖥".repeat(64)),
            "hosts" to listOf("localhost", "254.1.1", "1.2.3.256", "01.2.3.4", "+1.2.3.4").map { JSONArray(listOf(it)) } +
                listOf(JSONArray(List(9) { "10.0.0.1" })),
            "v" to listOf(2, "1"), "port" to listOf(0, 65536, "47391", 1.5),
            "did" to listOf("00".repeat(15), "-1".repeat(16)), "key" to listOf("not-a-key"),
        )
        for ((field, values) in invalid) for (value in values) {
            assertThrows("$field = $value", ShelfException.BadPairingCode::class.java) {
                ShelfPairing.parse(code(pairing.toJson().put(field, value)))
            }
        }
    }

    @Test fun gitHubAddresses() {
        val file = GitHubLocation.parse("https://github.com/o/r/blob/main/docs/a%20b.md#top")!!
        assertEquals(GitHubLocation("o", "r", "main", "docs/a b.md", true), file)
        assertEquals("https://raw.githubusercontent.com/o/r/main/docs/a%20b.md", file.rawUrl())
        assertEquals("img/p.png", file.resolve("../img/p.png"))
        assertEquals("docs/c.md", file.resolve("./c.md"))
        assertEquals("c.md", file.resolve("../../../c.md"))
        assertEquals(GitHubLocation("o", "r"), GitHubLocation.parse("github.com/o/r.git"))
        assertEquals(GitHubLocation("o", "r", "main", "a.md", true), GitHubLocation.parse("https://raw.githubusercontent.com/o/r/refs/heads/main/a.md"))
        assertEquals(GitHubLocation("o", "r", "main"), GitHubLocation.parse("GITHUB.COM/o/r/tree/main"))
        for (bad in listOf("", "o", "https://example.com/o/r", "file:///etc/passwd", "https://github.com/o/r/issues/12",
                "o/r/issues", "o/r/tree", "o/r/blob/main", "o/r/edit/main", "o/r/raw/main", "o/.git", "o/..",
                "o/r/tree/main/./file.md", "o/r/blob/main/%2E%2E/file.md", "o/r/blob/main/%00",
                "https://me@github.com/o/r", "https://github.com:443/o/r", "https://raw.githubusercontent.com/o/r/refs/heads/main")) {
            assertNull(bad, GitHubLocation.parse(bad))
        }
    }

    @Test fun streamedRepliesStopAtTheRealLimit() {
        val data = ByteArray(GitHubClient.LIMIT + 20)
        assertEquals(GitHubClient.LIMIT, GitHubClient.readBody(ByteArrayInputStream(data, 0, GitHubClient.LIMIT)).size)
        val stream = ByteArrayInputStream(data)
        assertThrows(GitHubException::class.java) { GitHubClient.readBody(stream) }
        assertEquals(19, stream.available())
    }

    @Test fun truncatedTreesNeverLookLikeCompleteResults() {
        val location = GitHubLocation("o", "r", "main", "docs")
        val tree = JSONArray(listOf("docs/sub/B.md", "docs/A.MARKDOWN", "docs/a.jpg", "docs2/other.md").map {
            JSONObject().put("type", "blob").put("path", it)
        })
        val response = JSONObject().put("tree", tree)
        assertEquals(listOf("docs/A.MARKDOWN", "docs/sub/B.md"), GitHubClient.markdownFiles(location, response))
        assertThrows(GitHubException::class.java) { GitHubClient.markdownFiles(location, response.put("truncated", true)) }
    }

    @Test fun lateResponsesCannotRecreateForgottenFilesOrOverwriteANewPairing() {
        val root = Files.createTempDirectory("reader-cache").toFile()
        try {
            val files = SavedFiles(root)
            var owner = 1
            val first = { owner == 1 }
            val path = "mac/images/sample"
            files.write(path, byteArrayOf(1), current = first)
            assertTrue(File(root, path).isFile)
            files.write("github/test.md", byteArrayOf(7))
            owner = 2
            files.remove("mac")
            files.write(path, byteArrayOf(2), current = first)
            assertFalse(File(root, "mac").exists())
            assertArrayEquals(byteArrayOf(7), files.read("github/test.md"))
            files.write(path, byteArrayOf(3), modified = 123456000L) { owner == 2 }
            assertEquals(123456000L, files.modified(path))
            files.write(path, byteArrayOf(4), current = first)
            files.remove(path, first)
            assertArrayEquals(byteArrayOf(3), files.read(path))
        } finally {
            root.deleteRecursively()
        }
    }

    @Test fun duplicateItemsDoNotCreateDuplicateListKeys() {
        val item = ShelfItem("1", "Guide.md", "Trips", 1_500, 1234, false)
        assertEquals(listOf(item), ShelfItem.list(JSONArray(listOf(item.toJson(), item.toJson()))))
        assertTrue(ShelfItem.cached(JSONArray(listOf(JSONObject()))).isEmpty())
    }

    @Test fun webExportOnlyEmbedsMarkedRelativeImages() = runBlocking {
        val requested = mutableListOf<String>()
        val body = """<img src="nonce-0"><img src="nonce-0"><img alt="missing" src="nonce-1"><img src="nonce-2">
            <p>https://shelf.invalid/image/other.png</p><a href="https://shelf.invalid/image/other.png">Example</a>"""
        val document = JSONObject().put("body", body).put("sources", JSONArray(listOf("Trip photo.png", "missing.jpg", "wrong.txt")))
        val html = webPage("Trip & <list>", "", document, "nonce-") { path ->
            requested += path
            when (path) {
                "Trip photo.png" -> Picture(byteArrayOf(1, 2, 3), "image/png")
                "wrong.txt" -> Picture(byteArrayOf(1), "text/html")
                else -> throw java.io.IOException()
            }
        }
        assertEquals(listOf("Trip photo.png", "missing.jpg", "wrong.txt"), requested)
        assertEquals(2, html.split("data:image/png;base64,AQID").size - 1)
        assertTrue("""<img alt="missing">""" in html)
        assertFalse("nonce-" in html || "data:text/html" in html)
        assertTrue("Trip &amp; &lt;list>" in html)
        assertTrue("default-src 'none'" in html && "no-referrer" in html)
    }
}
