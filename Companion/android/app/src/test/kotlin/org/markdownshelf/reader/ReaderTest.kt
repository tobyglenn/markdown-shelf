package org.markdownshelf.reader

import java.io.File
import java.math.BigInteger
import java.security.AlgorithmParameters
import java.security.KeyFactory
import java.security.spec.ECGenParameterSpec
import java.security.spec.ECParameterSpec
import java.security.spec.ECPrivateKeySpec
import java.util.Base64
import org.json.JSONObject
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Test

class ReaderTest {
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
        fun code(sid: String) = "mdshelf://pair?d=" + Base64.getUrlEncoder().withoutPadding().encodeToString(
            ShelfPairing(sid, "Mac", listOf("10.0.0.2"), 47391, "00".repeat(16), Base64.getUrlEncoder().withoutPadding().encodeToString(ByteArray(32)))
                .toJson().toString().toByteArray())
        assertEquals("ab-12", ShelfPairing.parse(code("ab-12")).sid)
        for (bad in listOf("", "https://pair?d=aa", "mdshelf://pair", "mdshelf://pair?d=!!", code("../x"), code(""))) {
            assertThrows(bad, ShelfException.BadPairingCode::class.java) { ShelfPairing.parse(bad) }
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
        for (bad in listOf("", "o", "https://example.com/o/r", "file:///etc/passwd", "https://github.com/o/r/issues/12")) {
            assertNull(bad, GitHubLocation.parse(bad))
        }
    }
}
