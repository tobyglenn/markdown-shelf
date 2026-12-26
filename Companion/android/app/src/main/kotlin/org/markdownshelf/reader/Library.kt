package org.markdownshelf.reader

import android.app.Application
import android.os.Build
import android.provider.Settings
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.AtomicFile
import android.webkit.MimeTypeMap
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.core.content.edit
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import java.io.File
import java.io.IOException
import java.security.KeyStore
import java.security.MessageDigest
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject

data class ShelfItem(val id: String, val name: String, val folder: String?, val modified: Long?, val size: Long, val isFolder: Boolean) {
    fun toJson(): JSONObject = JSONObject().put("id", id).put("name", name).put("folder", folder)
        .put("modified", modified?.let { it / 1000.0 }).put("size", size).put("dir", isFolder)

    companion object {
        fun list(items: JSONArray?): List<ShelfItem> = List(items?.length() ?: 0) { items!!.getJSONObject(it) }.map {
            ShelfItem(
                it.getString("id"), it.getString("name"), it.optString("folder").ifEmpty { null },
                if (it.has("modified")) (it.getDouble("modified") * 1000).toLong() else null, it.optLong("size"), it.optBoolean("dir"),
            )
        }
    }
}

/** Where a document comes from, which is also how its images and links are found. */
sealed interface Source {
    val name: String
    data class Mac(val server: String, val id: String, override val name: String) : Source
    data class GitHub(val location: GitHubLocation) : Source {
        override val name get() = location.path.substringAfterLast('/')
    }
}

sealed interface Screen {
    data object Home : Screen
    data class Folder(val server: String, val item: ShelfItem) : Screen
    data class Document(val source: Source) : Screen
    data object Credits : Screen
}

enum class MacState { Idle, Loading, Online, Offline }

data class PairedMac(
    val pairing: ShelfPairing,
    val recents: List<ShelfItem> = emptyList(),
    val folders: List<ShelfItem> = emptyList(),
    val state: MacState = MacState.Idle,
    /** Goes up each time the Mac is reached again, when open documents may be out of date. */
    val visits: Int = 0,
)

class LoadedDocument(val text: String, val isSavedCopy: Boolean = false)
class Picture(val data: ByteArray, val mime: String)

class Library(application: Application) : AndroidViewModel(application) {
    private val files = SavedFiles(File(application.filesDir, "shelf"))
    private val store = PairingStore(File(application.filesDir, "pairings"))
    private val preferences = application.getSharedPreferences("reader", 0)
    private val clients = mutableMapOf<String, ShelfClient>()
    private val deviceName: String =
        Settings.Global.getString(application.contentResolver, Settings.Global.DEVICE_NAME) ?: Build.MODEL

    val screens = mutableStateListOf<Screen>(Screen.Home)
    var macs by mutableStateOf(store.load().map { pairing ->
        val index = files.json("${pairing.sid}/index.json")
        PairedMac(pairing, ShelfItem.list(index?.optJSONArray("recents")), ShelfItem.list(index?.optJSONArray("folders")))
    })
        private set
    var github by mutableStateOf(files.json("github.json")?.optJSONArray("files")
        ?.let { list -> List(list.length()) { GitHubLocation.fromJson(list.getJSONObject(it)) } }.orEmpty())
        private set
    /** Goes up after every successful check, so an open folder knows when to look again. */
    var checks by mutableIntStateOf(0)
        private set
    private val watchers = mutableMapOf<String, Job>()
    private var savedScale by mutableFloatStateOf(preferences.getFloat("scale", 1f))
    var scale: Float
        get() = savedScale
        set(value) {
            savedScale = value.coerceIn(0.7f, 2f)
            preferences.edit { putFloat("scale", savedScale) }
        }

    private fun client(server: String): ShelfClient = clients.getOrPut(server) {
        val mac = macs.firstOrNull { it.pairing.sid == server } ?: throw ShelfException.Unreachable()
        ShelfClient(getApplication(), mac.pairing, deviceName)
    }

    /** Connects before saving, so a mistyped or expired code is never kept. */
    suspend fun pair(pairing: ShelfPairing) {
        val client = ShelfClient(getApplication(), pairing, deviceName)
        client.request("hello", "device" to deviceName)
        clients.put(pairing.sid, client)?.disconnect()
        macs = macs.filter { it.pairing.sid != pairing.sid } + PairedMac(pairing)
        store.save(macs.map { it.pairing })
        refresh(pairing.sid)
        watch(pairing.sid)
    }

    fun forget(server: String) {
        watchers.remove(server)?.cancel()
        clients.remove(server)?.let { viewModelScope.launch { it.disconnect() } }
        macs = macs.filter { it.pairing.sid != server }
        store.save(macs.map { it.pairing })
        files.remove(server)
    }

    fun refreshAll() = macs.forEach { mac -> viewModelScope.launch { refresh(mac.pairing.sid) } }

    /** Looks for new files for as long as the app is on screen. */
    fun startWatching() = macs.forEach { watch(it.pairing.sid) }

    fun stopWatching() {
        watchers.values.forEach { it.cancel() }
        watchers.clear()
    }

    private fun watch(server: String) {
        val job = viewModelScope.launch {
            clients[server]?.restart()
            var arriving = true
            var pause = 500L
            while (true) {
                // Wi-Fi is often not back yet right after unlocking, so the first tries come quickly.
                if (refresh(server, quietly = true, arriving)) {
                    arriving = false
                    pause = 5_000
                } else pause = minOf(pause * 2, 5_000)
                delay(pause)
            }
        }
        watchers.put(server, job)?.cancel()
    }

    /** Changes when an open document may have changed on its Mac. */
    fun stamp(source: Source): Any? = (source as? Source.Mac)?.let { document ->
        macs.firstOrNull { it.pairing.sid == document.server }?.let { mac -> mac.visits to mac.recents.firstOrNull { it.id == document.id }?.modified }
    }

    private fun update(server: String, change: (PairedMac) -> PairedMac) {
        macs = macs.map { if (it.pairing.sid == server) change(it) else it }
    }

    /** Returns whether the Mac answered. */
    suspend fun refresh(server: String, quietly: Boolean = false, arriving: Boolean = true): Boolean {
        val before = macs.firstOrNull { it.pairing.sid == server } ?: return false
        if (!quietly) update(server) { it.copy(state = MacState.Loading) }
        try {
            val client = client(server)
            if (before.state == MacState.Offline) client.restart()
            val recents = ShelfItem.list(client.request("recents").header.optJSONArray("items"))
            val folders = ShelfItem.list(client.request("roots").header.optJSONArray("items")).map { it.copy(isFolder = true) }
            val returned = arriving || before.state != MacState.Online
            update(server) { it.copy(recents = recents, folders = folders, state = MacState.Online, visits = if (returned) it.visits + 1 else it.visits) }
            checks++
            if (returned || recents != before.recents || folders != before.folders) withContext(Dispatchers.IO) {
                files.write("$server/index.json", JSONObject().put("recents", JSONArray(recents.map { it.toJson() }))
                    .put("folders", JSONArray(folders.map { it.toJson() })).toString().toByteArray())
                saveCopies(recents, server, client)
            }
            return true
        } catch (error: CancellationException) {
            throw error
        } catch (_: Exception) {
            update(server) { it.copy(state = MacState.Offline) }
            return false
        }
    }

    /** Keeps recent files readable away from the Mac. */
    private suspend fun saveCopies(items: List<ShelfItem>, server: String, client: ShelfClient) {
        for (item in items) {
            val path = "$server/${files.key(item.id)}.md"
            if (item.size >= 1_000_000 || files.modified(path) >= (item.modified ?: Long.MAX_VALUE)) continue
            try { files.write(path, client.request("file", "id" to item.id).body) } catch (_: ShelfException.Remote) { /* Skip this one. */ }
        }
    }

    suspend fun contents(server: String, folder: String): List<ShelfItem> =
        ShelfItem.list(client(server).request("list", "id" to folder).header.optJSONArray("items"))

    private fun savedPath(source: Source) = when (source) {
        is Source.Mac -> "${source.server}/${files.key(source.id)}.md"
        is Source.GitHub -> "github/${files.key(source.location.toString())}.md"
    }

    /** The copy on this phone, to show while the current version loads. */
    suspend fun saved(source: Source): LoadedDocument? = withContext(Dispatchers.IO) {
        files.read(savedPath(source))?.let { LoadedDocument(String(it)) }
    }

    suspend fun load(source: Source): LoadedDocument = withContext(Dispatchers.IO) {
        val path = savedPath(source)
        try {
            val data = when (source) {
                is Source.Mac -> client(source.server).request("file", "id" to source.id).body
                is Source.GitHub -> GitHubClient.text(source.location).toByteArray()
            }
            files.write(path, data)
            if (source is Source.GitHub) withContext(Dispatchers.Main) { remember(source.location) }
            LoadedDocument(String(data))
        } catch (error: Exception) {
            if (error is ShelfException.Remote) files.remove(path) // No longer shared.
            if (error !is ShelfException.Unreachable && error !is IOException) throw error
            LoadedDocument(String(files.read(path) ?: throw error), isSavedCopy = true)
        }
    }

    suspend fun image(path: String, source: Source): Picture = withContext(Dispatchers.IO) {
        val extension = path.substringAfterLast('.', "").lowercase()
        when (source) {
            is Source.Mac -> {
                val saved = "${source.server}/images/${files.key(source.id + "\n" + path)}"
                try {
                    val reply = client(source.server).request("asset", "id" to source.id, "path" to path)
                    files.write(saved, reply.body)
                    Picture(reply.body, reply.header.optString("mime"))
                } catch (error: ShelfException) {
                    Picture(files.read(saved) ?: throw error, mime(extension))
                }
            }
            is Source.GitHub -> Picture(GitHubClient.get(source.location.rawUrl(source.location.resolve(path))), mime(extension))
        }
    }

    private fun mime(extension: String) =
        if (extension == "svg") "image/svg+xml" else MimeTypeMap.getSingleton().getMimeTypeFromExtension(extension) ?: "application/octet-stream"

    /** Follows a relative link from one document to another. */
    suspend fun linked(path: String, source: Source): Source = when (source) {
        is Source.Mac -> client(source.server).request("link", "id" to source.id, "path" to path).header
            .let { Source.Mac(source.server, it.getString("id"), it.getString("name")) }
        is Source.GitHub -> Source.GitHub(source.location.file(source.location.resolve(path)))
    }

    private fun remember(location: GitHubLocation) = saveGitHub((listOf(location) + github.filter { it != location }).take(30))

    fun forget(location: GitHubLocation) {
        saveGitHub(github.filter { it != location })
        files.remove("github/${files.key(location.toString())}.md")
    }

    private fun saveGitHub(list: List<GitHubLocation>) {
        github = list
        files.write("github.json", JSONObject().put("files", JSONArray(list.map { it.toJson() })).toString().toByteArray())
    }
}

/** Copies kept in the app's private storage. */
class SavedFiles(private val root: File) {
    fun key(text: String): String = MessageDigest.getInstance("SHA-256").digest(text.toByteArray()).copyOf(16).toHex()
    fun modified(path: String): Long = File(root, path).lastModified()
    fun read(path: String): ByteArray? = try { File(root, path).readBytes() } catch (_: IOException) { null }
    fun json(path: String): JSONObject? = read(path)?.let { try { JSONObject(String(it)) } catch (_: Exception) { null } }
    fun remove(path: String) { File(root, path).deleteRecursively() }

    fun write(path: String, data: ByteArray) {
        val file = File(root, path)
        file.parentFile?.mkdirs()
        AtomicFile(file).run {
            val stream = startWrite()
            try { stream.write(data); finishWrite(stream) } catch (_: IOException) { failWrite(stream) }
        }
    }
}

/** Pairing secrets, encrypted with a key that never leaves this device's keystore. */
private class PairingStore(private val file: File) {
    private fun key(): SecretKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (store.getKey("pairings", null) as? SecretKey)?.let { return it }
        val purposes = KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").run {
            init(KeyGenParameterSpec.Builder("pairings", purposes).setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).setKeySize(256).build())
            generateKey()
        }
    }

    fun load(): List<ShelfPairing> = try {
        val data = file.readBytes()
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, data, 0, 12))
        val list = JSONArray(String(cipher.doFinal(data, 12, data.size - 12)))
        List(list.length()) { ShelfPairing.fromJson(list.getJSONObject(it)) }
    } catch (_: Exception) {
        emptyList() // Nothing paired yet, or the key is gone and the Macs must be paired again.
    }

    fun save(pairings: List<ShelfPairing>) {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding").apply { init(Cipher.ENCRYPT_MODE, key()) }
        file.writeBytes(cipher.iv + cipher.doFinal(JSONArray(pairings.map { it.toJson() }).toString().toByteArray()))
    }
}

/** What went wrong and what to do about it. */
val Throwable.shelfMessage: String
    get() = when (this) {
        is ShelfException.Remote -> when (code) {
            "denied", "unknown" -> "Your Mac isn’t sharing this file any more. Open it on the Mac to share it again."
            "too-large" -> "This file is too large to open on your phone."
            else -> "Your Mac couldn’t read this file."
        }
        is ShelfException.BadPairingCode -> "That isn’t a pairing code. On your Mac, choose File > Read on Your Phone."
        is ShelfException -> "Can’t reach your Mac. Check that the app is open there and that both are on the same network."
        is GitHubException -> message.orEmpty()
        else -> "Can’t connect. Check your internet connection and try again."
    }
