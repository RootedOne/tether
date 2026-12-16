package app.tether.core.ext

import app.tether.core.Bytes
import app.tether.core.Ext
import app.tether.core.FramingException
import app.tether.core.Message
import app.tether.core.P256
import app.tether.core.Proto
import app.tether.core.Record
import app.tether.core.RecordReader
import app.tether.core.SecureSession
import app.tether.core.SessionException
import app.tether.core.T
import org.json.JSONArray
import org.json.JSONObject
import java.io.EOFException
import java.io.InputStream
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.net.SocketTimeoutException
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.atomic.AtomicReference
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec

/** Lifecycle state of the opportunistic `x.tether.lan/1` encrypted TCP bulk lane (§7.11). */
enum class LanState { IDLE, CONNECTING, ACTIVE, FAILED }

/** Directional AES-256-GCM keys derived from one `x.tether.lan/1` offer ticket and secret. */
class LanKeys(val c2p: ByteArray, val p2c: ByteArray)

/** One-time encrypted-BLE offer advertising an ephemeral host LAN bulk-sync listener. */
class LanOffer(
    val addrs: List<String>,
    val port: Int,
    val ticketId: String,
    val secret: ByteArray,
    val ttlMs: Int = LanProtocol.DEFAULT_TTL_MS,
) {
    fun toJson(): JSONObject = JSONObject()
        .put("addrs", JSONArray(addrs))
        .put("port", port)
        .put("ticketId", ticketId)
        .put("secret", Bytes.b64url(secret))
        .put("ttlMs", ttlMs)

    override fun equals(other: Any?): Boolean = other is LanOffer &&
        addrs == other.addrs && port == other.port && ticketId == other.ticketId &&
        secret.contentEquals(other.secret) && ttlMs == other.ttlMs

    override fun hashCode(): Int {
        var r = addrs.hashCode()
        r = 31 * r + port
        r = 31 * r + ticketId.hashCode()
        r = 31 * r + secret.contentHashCode()
        return 31 * r + ttlMs
    }

    companion object {
        fun fromJson(o: JSONObject, allowLoopback: Boolean = false): LanOffer? {
            val arr = o.optJSONArray("addrs") ?: return null
            if (arr.length() == 0 || arr.length() > LanProtocol.MAX_ADDRS) return null
            val addrs = ArrayList<String>(arr.length())
            for (i in 0 until arr.length()) {
                val ip = arr.opt(i) as? String ?: continue
                if (LanProtocol.isAllowedAddress(ip, allowLoopback)) addrs += ip
            }
            if (addrs.isEmpty()) return null
            val port = (o.opt("port") as? Number)?.toInt() ?: return null
            if (port !in 1..65_535) return null
            val ticketId = o.opt("ticketId") as? String ?: return null
            if (ticketId.isBlank() || ticketId.length > LanProtocol.MAX_TICKET_LEN) return null
            val secretStr = o.opt("secret") as? String ?: return null
            val secret = runCatching { Bytes.unb64url(secretStr) }.getOrNull() ?: return null
            if (secret.size != LanProtocol.SECRET_BYTES) return null
            val ttlMs = (o.opt("ttlMs") as? Number)?.toInt() ?: LanProtocol.DEFAULT_TTL_MS
            if (ttlMs !in LanProtocol.MIN_TTL_MS..LanProtocol.MAX_TTL_MS) return null
            return LanOffer(addrs.distinct(), port, ticketId, secret, ttlMs)
        }
    }
}

/** Shared wire constants, crypto derivation, address filtering, and message allowlists for `x.tether.lan/1`. */
object LanProtocol {
    val HKDF_INFO = "tether/lan/1 keys".toByteArray(Charsets.UTF_8)
    const val SECRET_BYTES = 32
    const val TICKET_BYTES = 16
    const val MAX_TICKET_LEN = 64
    const val MAX_ADDRS = 8
    const val MIN_TTL_MS = 1_000
    const val MAX_TTL_MS = 60_000
    const val DEFAULT_TTL_MS = 15_000
    const val CONNECT_TIMEOUT_MS = 1_500
    const val HANDSHAKE_TIMEOUT_MS = 2_000
    const val IDLE_TIMEOUT_MS = 30_000
    const val MAX_CONTROL_BYTES = 65_000
    const val MAX_ACCEPT_ATTEMPTS = 8

    private val BULK_SYNC_TYPES = setOf(
        T.SMS_BATCH, T.CALLS_BATCH, T.CONTACTS_BATCH,
        T.SYNC_IDS, T.LISTS, T.SMS_SCHEDULED, T.SMS_UNREAD,
    )

    private val DENIED_IF = Regex("""^(rmnet|ccmni|pdp|wwan|tun|tap|ppp|lo|clat|v4-rmnet|dummy|ipsec|seth_lte|sit|gre|epdg).*""")
    private val ALLOWED_IF = Regex("""^(swlan|softap|ap|wlan|bt-pan|rndis|ncm|usb|en|eth|p2p).*""")

    fun deriveKeys(ticketId: String, secret: ByteArray): LanKeys {
        require(secret.size == SECRET_BYTES) { "secret must be 32 bytes" }
        val okm = P256.hkdf(ticketId.toByteArray(Charsets.UTF_8), secret, HKDF_INFO, 64)
        return LanKeys(okm.copyOfRange(0, 32), okm.copyOfRange(32, 64))
    }

    fun clientProof(ticketId: String, secret: ByteArray): ByteArray = hmac(secret, "C2P:$ticketId")
    fun hostProof(ticketId: String, secret: ByteArray): ByteArray = hmac(secret, "P2C:$ticketId")

    fun constantTimeEquals(a: ByteArray, b: ByteArray): Boolean = MessageDigest.isEqual(a, b)

    fun isAllowedBulkType(type: String): Boolean = type in BULK_SYNC_TYPES

    fun isAllowedInboundType(type: String): Boolean =
        type in BULK_SYNC_TYPES && !type.startsWith("call.") && !type.startsWith("audio.") &&
            type != T.UNPAIR && !type.startsWith(Ext.LAN)

    fun isAllowedInterface(iface: String): Boolean {
        val name = iface.lowercase()
        if (name.isEmpty() || DENIED_IF.matches(name)) return false
        return ALLOWED_IF.matches(name)
    }

    /** Strict dotted IPv4 check permitting RFC 1918, IPv4 link-local, and (only when [allowLoopback]) `127.0.0.1`. */
    fun isAllowedAddress(ip: String, allowLoopback: Boolean = false): Boolean {
        val parts = ip.split('.')
        if (parts.size != 4) return false
        val o = IntArray(4)
        for (i in 0..3) {
            val p = parts[i]
            if (p.isEmpty() || p.length > 3 || (p.length > 1 && p[0] == '0')) return false
            if (!p.all { it in '0'..'9' }) return false
            val v = p.toInt()
            if (v !in 0..255) return false
            o[i] = v
        }
        val a = o[0]; val b = o[1]; val c = o[2]; val d = o[3]
        if (allowLoopback && a == 127 && b == 0 && c == 0 && d == 1) return true
        if (a == 10) return true
        if (a == 172 && b in 16..31) return true
        if (a == 192 && b == 168) return true
        if (a == 169 && b == 254 && !(c == 0 && d == 0) && !(c == 255 && d == 255)) return true
        return false
    }

    private fun hmac(key: ByteArray, msg: String): ByteArray {
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(SecretKeySpec(key, "HmacSHA256"))
        return mac.doFinal(msg.toByteArray(Charsets.UTF_8))
    }

    internal fun readOneRecord(inp: InputStream, reader: RecordReader, deadlineMs: Long, maxBody: Int, clock: () -> Long): Record {
        val buf = ByteArray(4096)
        while (true) {
            reader.next()?.let { return it }
            if (reader.pendingBytes > maxBody + 3) throw FramingException("record too large")
            if (clock() >= deadlineMs) throw SocketTimeoutException("handshake timeout")
            val n = inp.read(buf)
            if (n < 0) throw EOFException("closed")
            if (n > 0) reader.append(buf, 0, n)
        }
    }
}

/**
 * Host-side (Android SIM phone) `x.tether.lan/1` extension. Opens an ephemeral TCP listener on demand, sends a
 * one-time encrypted-BLE ticket offer, completes mutual `0xFF` proof verification, transmits `bulk` sync envelopes
 * over AES-256-GCM records, and auto-closes after [idleTimeoutMs] of inactivity or on any socket error.
 */
class LanHostExtension(
    private val addressProvider: () -> List<String> = { emptyList() },
    private val bindHost: String? = null,
    private val allowLoopback: Boolean = false,
    private val ttlMs: Int = LanProtocol.DEFAULT_TTL_MS,
    private val handshakeTimeoutMs: Int = LanProtocol.HANDSHAKE_TIMEOUT_MS,
    private val idleTimeoutMs: Int = LanProtocol.IDLE_TIMEOUT_MS,
    private val onStateChanged: ((ExtensionLink, LanState) -> Unit)? = null,
    private val clock: () -> Long = { System.nanoTime() / 1_000_000L },
    private val rng: SecureRandom = SecureRandom(),
) : TetherExtension {
    override val id = Ext.LAN
    override val types = setOf(Ext.LAN)

    @Volatile private var host: ExtensionHost? = null
    private val slots = ConcurrentHashMap<ExtensionLink, Slot>()

    private class Slot(
        val link: ExtensionLink,
        val server: ServerSocket,
        val expiresAtMs: Long,
    ) {
        val writeLock = Any()
        val ready = CountDownLatch(1)
        @Volatile var socket: Socket? = null
        @Volatile var crypto: SecureSession? = null
        @Volatile var verified = false
        @Volatile var closed = false
        @Volatile var state = LanState.CONNECTING
        @Volatile var lastBulkAtMs = 0L

        fun shutdown() {
            closed = true
            verified = false
            ready.countDown()
            runCatching { server.close() }
            runCatching { socket?.close() }
            socket = null
            crypto = null
        }
    }

    override fun start(host: ExtensionHost) {
        this.host = host
    }

    override fun stop() {
        host = null
        for (link in slots.keys.toList()) close(link)
    }

    override fun onLink(session: ExtensionSession, up: Boolean) {
        if (!up) close(session.link)
    }

    override fun onMessage(session: ExtensionSession, message: Message) {
        if (message.re != null || message.t != Ext.LAN) return
        if (message.b.has("ticketId")) return
        offerOn(session, replyTo = message)
    }

    fun isActive(link: ExtensionLink): Boolean = slots[link]?.let { it.verified && !it.closed } == true

    fun state(link: ExtensionLink): LanState = slots[link]?.takeIf { !it.closed }?.state ?: LanState.IDLE

    /** Sends a fresh one-time LAN offer over BLE for [link], or returns null when ineligible. */
    fun offer(link: ExtensionLink, replyTo: Message? = null): LanOffer? {
        val session = host?.sessions()?.firstOrNull { it.link === link } ?: return null
        return offerOn(session, replyTo)
    }

    private fun offerOn(session: ExtensionSession, replyTo: Message? = null): LanOffer? {
        val link = session.link
        if (session.dry || link.inCall) return null
        val addrs = addressProvider()
            .filter { LanProtocol.isAllowedAddress(it, allowLoopback) }
            .distinct()
            .take(LanProtocol.MAX_ADDRS)
        if (addrs.isEmpty()) return null

        val ticketBytes = ByteArray(LanProtocol.TICKET_BYTES).also(rng::nextBytes)
        val secret = ByteArray(LanProtocol.SECRET_BYTES).also(rng::nextBytes)
        val ticketId = Bytes.b64url(ticketBytes)
        val server = try {
            ServerSocket().apply {
                reuseAddress = true
                bind(InetSocketAddress(bindHost?.let(InetAddress::getByName), 0), 8)
                soTimeout = minOf(250, maxOf(25, ttlMs / 4))
            }
        } catch (t: Throwable) {
            host?.log("lan: bind failed: ${t.message}")
            return null
        }

        val offer = LanOffer(addrs, server.localPort, ticketId, secret, ttlMs)
        val slot = Slot(link, server, clock() + ttlMs)
        slots.put(link, slot)?.shutdown()
        onStateChanged?.invoke(link, LanState.CONNECTING)

        val sent = if (replyTo?.id != null) session.reply(replyTo, offer.toJson()) else session.send(Ext.LAN, offer.toJson())
        if (!sent) {
            closeSlot(link, slot)
            return null
        }

        Thread({ runSlot(slot, ticketId, secret) }, "lan-host-${offer.port}").apply { isDaemon = true }.start()
        return offer
    }

    /** Ensures an active LAN lane for [link], waiting up to [waitMs] for handshake completion if eligible. */
    fun prepare(link: ExtensionLink, waitMs: Long = LanProtocol.CONNECT_TIMEOUT_MS.toLong()): Boolean {
        val existing = slots[link]
        if (existing != null && !existing.closed) {
            if (existing.verified) {
                existing.lastBulkAtMs = clock()
                return true
            }
            if (clock() < existing.expiresAtMs) {
                runCatching { existing.ready.await(waitMs, TimeUnit.MILLISECONDS) }
                return existing.verified && !existing.closed
            }
            closeSlot(link, existing)
        }
        if (offer(link) == null) return false
        val slot = slots[link] ?: return false
        runCatching { slot.ready.await(waitMs, TimeUnit.MILLISECONDS) }
        return slot.verified && !slot.closed
    }

    /**
     * Seals and writes one bulk control envelope onto the verified LAN socket for [link].
     * Returns false on any error or when inactive; callers immediately re-queue the exact envelope on BLE.
     */
    fun trySendBulk(link: ExtensionLink, payload: ByteArray): Boolean {
        if (payload.size > LanProtocol.MAX_CONTROL_BYTES) return false
        val slot = slots[link] ?: return false
        if (!slot.verified || slot.closed) return false
        synchronized(slot.writeLock) {
            val sock = slot.socket
            val crypto = slot.crypto
            if (!slot.verified || slot.closed || sock == null || crypto == null || sock.isClosed) return false
            return try {
                val wire = crypto.seal(Proto.CH_CONTROL, payload).encoded()
                val out = sock.getOutputStream()
                out.write(wire)
                out.flush()
                slot.lastBulkAtMs = clock()
                true
            } catch (t: Throwable) {
                host?.log("lan: bulk write failed, falling back to BLE: ${t.message}")
                closeSlot(link, slot)
                false
            }
        }
    }

    fun close(link: ExtensionLink) {
        slots.remove(link)?.let {
            it.shutdown()
            it.state = LanState.IDLE
            onStateChanged?.invoke(link, LanState.IDLE)
        }
    }

    private fun closeSlot(link: ExtensionLink, slot: Slot) {
        val removed = slots.remove(link, slot)
        slot.shutdown()
        if (removed) {
            slot.state = LanState.IDLE
            onStateChanged?.invoke(link, LanState.IDLE)
        }
    }

    private fun runSlot(slot: Slot, ticketId: String, secret: ByteArray) {
        val keys = LanProtocol.deriveKeys(ticketId, secret)
        val expectedClient = LanProtocol.clientProof(ticketId, secret)
        val hostProof = LanProtocol.hostProof(ticketId, secret)
        var attempts = 0
        try {
            while (!slot.closed && !slot.verified && clock() < slot.expiresAtMs && attempts < LanProtocol.MAX_ACCEPT_ATTEMPTS) {
                val client = try {
                    slot.server.accept()
                } catch (_: SocketTimeoutException) {
                    continue
                } catch (_: Throwable) {
                    break
                }
                attempts++
                if (verifyClient(slot, client, keys, expectedClient, hostProof)) {
                    runCatching { slot.server.close() }
                    break
                }
                runCatching { client.close() }
            }
            if (!slot.verified || slot.closed) return
            val sock = slot.socket ?: return
            sock.soTimeout = minOf(1_000, maxOf(25, idleTimeoutMs / 4))
            val inp = sock.getInputStream()
            val drain = ByteArray(256)
            while (!slot.closed && !sock.isClosed) {
                if (clock() - slot.lastBulkAtMs >= idleTimeoutMs) break
                try {
                    inp.read(drain)
                } catch (_: SocketTimeoutException) {
                    continue
                }
                break // EOF, reset, or unexpected inbound byte closes lane
            }
        } catch (_: Throwable) {
            // Closed cleanly below; BLE remains unaffected.
        } finally {
            closeSlot(slot.link, slot)
        }
    }

    private fun verifyClient(
        slot: Slot,
        client: Socket,
        keys: LanKeys,
        expectedClient: ByteArray,
        hostProof: ByteArray,
    ): Boolean = try {
        client.tcpNoDelay = true
        client.soTimeout = handshakeTimeoutMs
        val crypto = SecureSession(sendKey = keys.p2c, recvKey = keys.c2p)
        val reader = RecordReader()
        val rec = LanProtocol.readOneRecord(client.getInputStream(), reader, clock() + handshakeTimeoutMs, 256, clock)
        val (ch, payload) = crypto.open(rec)
        if (ch != Proto.CH_FINISH || !LanProtocol.constantTimeEquals(payload, expectedClient)) false
        else {
            val reply = crypto.seal(Proto.CH_FINISH, hostProof).encoded()
            client.getOutputStream().apply { write(reply); flush() }
            synchronized(slot.writeLock) {
                if (slot.closed) return false
                slot.socket = client
                slot.crypto = crypto
                slot.lastBulkAtMs = clock()
                slot.verified = true
                slot.state = LanState.ACTIVE
            }
            slot.ready.countDown()
            onStateChanged?.invoke(slot.link, LanState.ACTIVE)
            true
        }
    } catch (_: SessionException) {
        false
    } catch (_: FramingException) {
        false
    } catch (_: Throwable) {
        false
    }
}

/**
 * Client-side (Android client / JVM) `x.tether.lan/1` extension. Accepts encrypted-BLE offers, races candidate
 * private IPv4 addresses within [connectTimeoutMs], verifies the mutual `0xFF` proof, decodes sealed bulk sync
 * messages into [onMessage], and closes silently on error, disconnect, or [idleTimeoutMs] inactivity.
 */
class LanClientExtension(
    var onMessage: ((Message) -> Unit)? = null,
    var onStateChanged: ((LanState, Long) -> Unit)? = null,
    var allowLoopback: Boolean = false,
    var connectTimeoutMs: Int = LanProtocol.CONNECT_TIMEOUT_MS,
    var handshakeTimeoutMs: Int = LanProtocol.HANDSHAKE_TIMEOUT_MS,
    var idleTimeoutMs: Int = LanProtocol.IDLE_TIMEOUT_MS,
    private val clock: () -> Long = { System.nanoTime() / 1_000_000L },
) : TetherExtension {
    override val id = Ext.LAN
    override val types = setOf(Ext.LAN)

    @Volatile private var host: ExtensionHost? = null
    @Volatile var state: LanState = LanState.IDLE; private set
    @Volatile private var activeSocket: Socket? = null
    private val generation = AtomicLong(0L)

    override fun start(host: ExtensionHost) {
        this.host = host
    }

    override fun stop() {
        host = null
        close()
    }

    override fun onLink(session: ExtensionSession, up: Boolean) {
        if (!up) close()
    }

    fun request(session: ExtensionSession): Int? = session.request(Ext.LAN, JSONObject())

    override fun onMessage(session: ExtensionSession, message: Message) {
        if (message.t != Ext.LAN) return
        if (session.link.inCall) return
        val offer = LanOffer.fromJson(message.b, allowLoopback) ?: return
        connect(offer)
    }

    fun connect(offer: LanOffer) {
        val filtered = offer.addrs.filter { LanProtocol.isAllowedAddress(it, allowLoopback) }.distinct().take(4)
        if (filtered.isEmpty()) return
        val gen = generation.incrementAndGet()
        runCatching { activeSocket?.close() }
        activeSocket = null
        updateState(gen, LanState.CONNECTING, 0L)
        Thread({ runClient(gen, offer, filtered) }, "lan-client-$gen").apply { isDaemon = true }.start()
    }

    fun close() {
        generation.incrementAndGet()
        runCatching { activeSocket?.close() }
        activeSocket = null
        if (state != LanState.IDLE) {
            state = LanState.IDLE
            onStateChanged?.invoke(LanState.IDLE, 0L)
        }
    }

    private fun updateState(gen: Long, next: LanState, bytes: Long) {
        if (generation.get() != gen) return
        if (state == next && bytes == 0L) return
        state = next
        onStateChanged?.invoke(next, bytes)
    }

    private fun runClient(gen: Long, offer: LanOffer, addrs: List<String>) {
        var bytesReceived = 0L
        val sock = connectFirst(addrs, offer.port, connectTimeoutMs)
        if (sock == null || generation.get() != gen) {
            runCatching { sock?.close() }
            updateState(gen, LanState.IDLE, 0L)
            return
        }
        activeSocket = sock
        try {
            sock.tcpNoDelay = true
            sock.soTimeout = handshakeTimeoutMs
            val keys = LanProtocol.deriveKeys(offer.ticketId, offer.secret)
            val crypto = SecureSession(sendKey = keys.c2p, recvKey = keys.p2c)
            val clientProof = LanProtocol.clientProof(offer.ticketId, offer.secret)
            val expectedHost = LanProtocol.hostProof(offer.ticketId, offer.secret)
            sock.getOutputStream().apply {
                write(crypto.seal(Proto.CH_FINISH, clientProof).encoded())
                flush()
            }
            val inp = sock.getInputStream()
            val reader = RecordReader()
            val reply = LanProtocol.readOneRecord(inp, reader, clock() + handshakeTimeoutMs, 256, clock)
            val (rch, rpayload) = crypto.open(reply)
            if (rch != Proto.CH_FINISH || !LanProtocol.constantTimeEquals(rpayload, expectedHost)) return

            updateState(gen, LanState.ACTIVE, 0L)
            sock.soTimeout = minOf(1_000, maxOf(25, idleTimeoutMs / 4))
            var lastAt = clock()
            val buf = ByteArray(65_536)
            while (generation.get() == gen && !sock.isClosed) {
                while (true) {
                    val rec = reader.next() ?: break
                    val (ch, payload) = crypto.open(rec)
                    if (ch != Proto.CH_CONTROL || payload.size > LanProtocol.MAX_CONTROL_BYTES) return
                    val msg = Message.parse(payload)
                    if (!LanProtocol.isAllowedInboundType(msg.t)) return
                    bytesReceived += rec.body.size + 3L
                    lastAt = clock()
                    onMessage?.invoke(msg)
                }
                if (reader.pendingBytes > LanProtocol.MAX_CONTROL_BYTES + 64) return
                if (clock() - lastAt >= idleTimeoutMs) return
                val n = try {
                    inp.read(buf)
                } catch (_: SocketTimeoutException) {
                    continue
                }
                if (n < 0) return
                if (n > 0) reader.append(buf, 0, n)
            }
        } catch (_: Throwable) {
            // Silent fallback to primary BLE link.
        } finally {
            runCatching { sock.close() }
            if (activeSocket === sock) activeSocket = null
            updateState(gen, LanState.IDLE, bytesReceived)
        }
    }

    private fun connectFirst(addrs: List<String>, port: Int, timeoutMs: Int): Socket? {
        if (addrs.size == 1) {
            return try {
                Socket().apply { connect(InetSocketAddress(InetAddress.getByName(addrs[0]), port), timeoutMs) }
            } catch (_: Throwable) {
                null
            }
        }
        val winner = AtomicReference<Socket?>(null)
        val cancelled = AtomicBoolean(false)
        val remaining = AtomicInteger(addrs.size)
        val done = CountDownLatch(1)
        for (ip in addrs) {
            Thread({
                val s = try {
                    Socket().apply { connect(InetSocketAddress(InetAddress.getByName(ip), port), timeoutMs) }
                } catch (_: Throwable) {
                    null
                }
                if (s != null) {
                    if (cancelled.get() || !winner.compareAndSet(null, s)) {
                        runCatching { s.close() }
                    } else {
                        done.countDown()
                    }
                }
                if (remaining.decrementAndGet() == 0) done.countDown()
            }, "lan-dial").apply { isDaemon = true }.start()
        }
        runCatching { done.await(timeoutMs.toLong(), TimeUnit.MILLISECONDS) }
        cancelled.set(true)
        return winner.get()
    }
}
