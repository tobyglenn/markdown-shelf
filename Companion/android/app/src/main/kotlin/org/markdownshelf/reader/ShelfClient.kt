package org.markdownshelf.reader

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import java.io.DataInputStream
import java.io.IOException
import java.net.InetSocketAddress
import java.net.Socket
import java.util.concurrent.ConcurrentLinkedQueue
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONObject

/** Talks to one paired Mac, one request at a time, reconnecting when needed. */
class ShelfClient(private val context: Context, private val pairing: ShelfPairing, private val deviceName: String) {
    private class Link(val socket: Socket, val input: DataInputStream, val session: ShelfSession)

    private val lock = Mutex()
    @Volatile private var link: Link? = null
    @Volatile private var failedAt = 0L
    @Volatile private var closed = false

    suspend fun request(op: String, vararg fields: Pair<String, String>): ShelfMessage = withContext(Dispatchers.IO) {
        val message = ShelfMessage(JSONObject(mapOf("op" to op, *fields)))
        val reply = lock.withLock {
            // The Mac may have gone away since the last request, so try once more on a new connection.
            if (closed) throw ShelfException.Unreachable()
            link?.let { open -> try { return@withLock exchange(message, open) } catch (_: Exception) { drop() } }
            if (closed) throw ShelfException.Unreachable()
            val open = connect().also { link = it }
            try {
                if (closed) throw ShelfException.Unreachable()
                if (op != "hello") {
                    val greeting = exchange(ShelfMessage(JSONObject(mapOf("op" to "hello", "device" to deviceName))), open)
                    if (!greeting.header.optBoolean("ok")) return@withLock greeting
                }
                exchange(message, open)
            } catch (error: Exception) {
                drop()
                throw if (error is IOException) ShelfException.Unreachable() else error
            }
        }
        if (!reply.header.optBoolean("ok")) throw ShelfException.Remote(reply.header.optString("error"))
        reply
    }

    fun disconnect() {
        closed = true
        drop()
    }

    /** Gives up on a connection that may have died while the phone slept, so the next request opens a new one at once. */
    suspend fun restart() = withContext(Dispatchers.IO) {
        failedAt = 0
        link?.socket?.closeQuietly()
    }

    private fun drop() {
        link?.socket?.closeQuietly()
        link = null
    }

    private fun Socket.closeQuietly() {
        try { close() } catch (_: IOException) { /* Already disconnected. */ }
    }

    private fun exchange(message: ShelfMessage, link: Link): ShelfMessage {
        link.socket.getOutputStream().write(link.session.seal(message))
        val length = link.input.readInt()
        if (length !in 17..ShelfSession.MAX_RESPONSE) throw ShelfException.BadFrame()
        return link.session.open(ByteArray(length).also(link.input::readFully))
    }

    /** Tries Bonjour and every known address at once and keeps the first that answers. */
    private suspend fun connect(): Link = coroutineScope {
        // A page with many pictures shouldn't wait for each one while the Mac is away.
        if (System.nanoTime() - failedAt < 5_000_000_000 && failedAt != 0L) throw ShelfException.Unreachable()
        val results = Channel<Link?>(Channel.UNLIMITED)
        val sockets = ConcurrentLinkedQueue<Socket>()
        fun attempt(address: InetSocketAddress): Link? {
            val socket = Socket().also(sockets::add)
            return try { open(socket, address) } catch (_: Exception) { socket.closeQuietly(); null }
        }
        val attempts = pairing.hosts.map { host ->
            launch(Dispatchers.IO) { results.send(attempt(InetSocketAddress(host, pairing.port))) }
        } + launch(Dispatchers.IO) {
            // NSD may be unavailable, busy, or denied. The numeric addresses
            // from the code can still work independently.
            val address = try { discover() } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: RuntimeException) {
                null
            }
            results.send(address?.let(::attempt))
        }
        var found: Link? = null
        try {
            for (i in attempts.indices) {
                found = results.receive()
                if (found != null) break
            }
        } finally { // Also when cancelled, which can't interrupt a socket that is still connecting.
            attempts.forEach { it.cancel() }
            sockets.filter { it !== found?.socket }.forEach { it.closeQuietly() }
        }
        failedAt = if (found == null) System.nanoTime() else 0
        found ?: throw ShelfException.Unreachable()
    }

    private fun open(socket: Socket, address: InetSocketAddress): Link {
        socket.connect(address, 6_000)
        socket.soTimeout = 6_000
        val input = DataInputStream(socket.getInputStream().buffered())
        val key = ShelfSession.newKey()
        val hello = ShelfSession.clientHello(pairing.deviceId, key)
        socket.getOutputStream().write(hello)
        val reply = ByteArray(ShelfSession.SERVER_HELLO_LENGTH).also(input::readFully)
        val session = ShelfSession.client(hello, reply, key.private, pairing.secret)
        socket.soTimeout = 30_000
        return Link(socket, input, session)
    }

    @Suppress("DEPRECATION") // The replacement needs Android 14.
    private suspend fun discover(): InetSocketAddress? {
        val manager = context.getSystemService(NsdManager::class.java) ?: return null
        val address = CompletableDeferred<InetSocketAddress?>()
        val listener = object : NsdManager.DiscoveryListener {
            override fun onServiceFound(service: NsdServiceInfo) {
                if (service.serviceName != pairing.sid || address.isCompleted) return
                val resolver = object : NsdManager.ResolveListener {
                    override fun onServiceResolved(info: NsdServiceInfo) {
                        address.complete(info.host?.takeIf { info.port in 1..65535 }?.let { InetSocketAddress(it, info.port) })
                    }
                    override fun onResolveFailed(info: NsdServiceInfo, code: Int) { address.complete(null) }
                }
                // This callback runs on Android's NSD thread, outside the calling coroutine.
                try { manager.resolveService(service, resolver) } catch (_: RuntimeException) { address.complete(null) }
            }
            override fun onStartDiscoveryFailed(type: String, code: Int) { address.complete(null) }
            override fun onStopDiscoveryFailed(type: String, code: Int) {}
            override fun onDiscoveryStarted(type: String) {}
            override fun onDiscoveryStopped(type: String) {}
            override fun onServiceLost(service: NsdServiceInfo) {}
        }
        manager.discoverServices(ShelfSession.SERVICE_TYPE, NsdManager.PROTOCOL_DNS_SD, listener)
        return try {
            withTimeoutOrNull(5_000) { address.await() }
        } finally {
            address.cancel()
            try { manager.stopServiceDiscovery(listener) } catch (_: IllegalArgumentException) { /* It never started. */ }
        }
    }
}
