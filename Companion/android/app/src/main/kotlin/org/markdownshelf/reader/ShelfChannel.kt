package org.markdownshelf.reader

import java.math.BigInteger
import java.nio.ByteBuffer
import java.security.AlgorithmParameters
import java.security.GeneralSecurityException
import java.security.KeyFactory
import java.security.KeyPair
import java.security.KeyPairGenerator
import java.security.MessageDigest
import java.security.PrivateKey
import java.security.interfaces.ECPublicKey
import java.security.spec.ECGenParameterSpec
import java.security.spec.ECParameterSpec
import java.security.spec.ECPoint
import java.security.spec.ECPublicKeySpec
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.KeyAgreement
import javax.crypto.Mac
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject

// Pairing, key agreement and framing. See Companion/PROTOCOL.md; the Swift
// version is Companion/Shared/ShelfChannel.swift.

sealed class ShelfException(message: String) : Exception(message) {
    class BadPairingCode : ShelfException("bad pairing code")
    class BadHandshake : ShelfException("bad handshake")
    class BadFrame : ShelfException("bad frame")
    class Unreachable : ShelfException("unreachable")
    class Remote(val code: String) : ShelfException(code)
}

data class ShelfPairing(
    val sid: String,
    val name: String,
    val hosts: List<String>,
    val port: Int,
    val did: String,
    val key: String,
) {
    val deviceId: ByteArray get() = did.hexToBytes()
    val secret: ByteArray get() = Base64.getUrlDecoder().decode(key)

    fun toJson(): JSONObject = JSONObject().put("v", 1).put("sid", sid).put("name", name)
        .put("hosts", JSONArray(hosts)).put("port", port).put("did", did).put("key", key)

    companion object {
        private const val PREFIX = "mdshelf://pair?d="
        private val serverID = Regex("[A-Za-z0-9-]{1,63}")
        private val deviceID = Regex("[A-Fa-f0-9]{32}")

        // v1 Mac codes contain a short list of numeric IPv4 addresses. Bonjour
        // handles the case where none were available when the code was made.
        private fun validHost(host: String): Boolean {
            val parts = host.split('.')
            return parts.size == 4 && parts.all { octet ->
                octet.length in 1..3 && octet.all { it in '0'..'9' } &&
                    (octet.length == 1 || octet.first() != '0') && octet.toInt() <= 255
            }
        }

        fun parse(text: String): ShelfPairing = try {
            val code = text.trim()
            require(code.length <= 4096 && code.startsWith(PREFIX))
            val value = code.substring(PREFIX.length)
            fromJson(JSONObject(String(Base64.getUrlDecoder().decode(value))))
        } catch (_: Exception) {
            throw ShelfException.BadPairingCode()
        }

        fun fromJson(json: JSONObject): ShelfPairing {
            val hosts = json.getJSONArray("hosts")
            require(hosts.length() <= 8 && json.get("v") == 1)
            val pairing = ShelfPairing(
                json.get("sid") as String, json.get("name") as String, List(hosts.length()) { hosts.get(it) as String },
                json.get("port") as Int, json.get("did") as String, json.get("key") as String,
            )
            // Server IDs name cache folders. GitHub has its own reserved folder.
            require(serverID.matches(pairing.sid) && !pairing.sid.equals("github", ignoreCase = true))
            require(pairing.name.isNotBlank() && pairing.name.toByteArray().size <= 255 && pairing.name.none(Char::isISOControl))
            require(pairing.hosts.all(::validHost) && pairing.port in 1..65535)
            require(deviceID.matches(pairing.did) && pairing.secret.size == 32)
            return pairing
        }
    }
}

class ShelfMessage(val header: JSONObject, val body: ByteArray = ByteArray(0)) {
    fun encoded(): ByteArray {
        val json = header.toString().toByteArray()
        return ByteBuffer.allocate(4 + json.size + body.size).putInt(json.size).put(json).put(body).array()
    }

    companion object {
        fun decode(data: ByteArray): ShelfMessage {
            if (data.size < 4) throw ShelfException.BadFrame()
            val length = ByteBuffer.wrap(data).int
            if (length !in 0..data.size - 4) throw ShelfException.BadFrame()
            val header = try { JSONObject(String(data, 4, length)) } catch (_: JSONException) { throw ShelfException.BadFrame() }
            return ShelfMessage(header, data.copyOfRange(4 + length, data.size))
        }
    }
}

/** The phone's side of a session. Not thread safe. */
class ShelfSession private constructor(private val sendKey: SecretKeySpec, private val receiveKey: SecretKeySpec) {
    private var sent = 0L
    private var received = 0L

    /** Returns the complete frame, including its length prefix. */
    fun seal(message: ShelfMessage): ByteArray {
        val payload = cipher(Cipher.ENCRYPT_MODE, sendKey, sent++).doFinal(message.encoded())
        return ByteBuffer.allocate(4 + payload.size).putInt(payload.size).put(payload).array()
    }

    /** Takes a frame without its length prefix. */
    fun open(payload: ByteArray): ShelfMessage {
        val plain = try {
            cipher(Cipher.DECRYPT_MODE, receiveKey, received).doFinal(payload)
        } catch (_: GeneralSecurityException) {
            throw ShelfException.BadFrame()
        }
        received++
        return ShelfMessage.decode(plain)
    }

    private fun cipher(mode: Int, key: SecretKeySpec, counter: Long): Cipher {
        val nonce = ByteBuffer.allocate(12).putInt(0).putLong(counter).array()
        return Cipher.getInstance("AES/GCM/NoPadding").apply { init(mode, key, GCMParameterSpec(128, nonce)) }
    }

    companion object {
        const val SERVICE_TYPE = "_mdshelf._tcp"
        const val SERVER_HELLO_LENGTH = 4 + 65
        const val MAX_RESPONSE = 32 * 1024 * 1024
        private val magic = "MDS1".toByteArray()

        fun newKey(): KeyPair = KeyPairGenerator.getInstance("EC").apply { initialize(ECGenParameterSpec("secp256r1")) }.generateKeyPair()

        fun clientHello(deviceId: ByteArray, key: KeyPair): ByteArray {
            val point = (key.public as ECPublicKey).w
            return magic + deviceId + byteArrayOf(4) + point.affineX.fixed32() + point.affineY.fixed32()
        }

        fun client(hello: ByteArray, reply: ByteArray, key: PrivateKey, secret: ByteArray): ShelfSession {
            if (reply.size != SERVER_HELLO_LENGTH || !reply.copyOf(4).contentEquals(magic) || reply[4] != 4.toByte()) {
                throw ShelfException.BadHandshake()
            }
            val shared = try {
                val curve = AlgorithmParameters.getInstance("EC").apply { init(ECGenParameterSpec("secp256r1")) }
                    .getParameterSpec(ECParameterSpec::class.java)
                val point = ECPoint(BigInteger(1, reply.copyOfRange(5, 37)), BigInteger(1, reply.copyOfRange(37, 69)))
                val peer = KeyFactory.getInstance("EC").generatePublic(ECPublicKeySpec(point, curve))
                KeyAgreement.getInstance("ECDH").run { init(key); doPhase(peer, true); generateSecret() }
            } catch (_: GeneralSecurityException) {
                throw ShelfException.BadHandshake()
            }
            val salt = MessageDigest.getInstance("SHA-256").digest(hello + reply)
            val extracted = hmac(salt, shared + secret)
            // One block of HKDF-Expand is exactly the 32 bytes needed.
            fun expand(info: String) = SecretKeySpec(hmac(extracted, info.toByteArray() + 1), "AES")
            return ShelfSession(expand("mdshelf c2s"), expand("mdshelf s2c"))
        }

        private fun hmac(key: ByteArray, data: ByteArray): ByteArray =
            Mac.getInstance("HmacSHA256").run { init(SecretKeySpec(key, "HmacSHA256")); doFinal(data) }

        private fun BigInteger.fixed32(): ByteArray {
            val bytes = toByteArray()
            return if (bytes.size > 32) bytes.copyOfRange(bytes.size - 32, bytes.size) else ByteArray(32 - bytes.size) + bytes
        }
    }
}

fun String.hexToBytes(): ByteArray {
    require(length % 2 == 0)
    return ByteArray(length / 2) { substring(it * 2, it * 2 + 2).toInt(16).toByte() }
}

fun ByteArray.toHex(): String = joinToString("") { "%02x".format(it) }
