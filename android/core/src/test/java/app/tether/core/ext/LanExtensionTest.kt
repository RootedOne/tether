package app.tether.core.ext

import app.tether.core.Bytes
import app.tether.core.Ext
import app.tether.core.Message
import app.tether.core.Proto
import app.tether.core.Record
import app.tether.core.RecordReader
import app.tether.core.SecureSession
import app.tether.core.T
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.atomic.AtomicReference

class LanExtensionTest {
    private class FakeLink(
        override val transport: String = "l2cap",
        override var inCall: Boolean = false,
        override var dry: Boolean = false,
    ) : ExtensionLink {
        override val peerName = "Test iPhone"
        override val peerKind = "iphone"
        val sent = CopyOnWriteArrayList<Message>()
        override fun send(m: Message): Boolean {
            sent += m
            return true
        }
    }

    private fun fixture(): JSONObject {
        val dir = File(javaClass.classLoader!!.getResource("fixtures")!!.toURI())
        return JSONObject(File(dir, "${Ext.LAN}.json").readText())
    }

    private fun closedLocalPort(): Int = ServerSocket(0, 1, InetAddress.getByName("127.0.0.1")).use { it.localPort }

    @Test fun fixtureCryptoVectorsAndOfferValidation() {
        val fx = fixture()
        val crypto = fx.getJSONObject("crypto")
        val ticketId = crypto.getString("ticketId")
        val secret = Bytes.unb64url(crypto.getString("secret"))
        val keys = LanProtocol.deriveKeys(ticketId, secret)
        assertEquals(crypto.getString("k_c2p"), Bytes.hex(keys.c2p))
        assertEquals(crypto.getString("k_p2c"), Bytes.hex(keys.p2c))
        assertEquals(crypto.getString("c_proof"), Bytes.hex(LanProtocol.clientProof(ticketId, secret)))
        assertEquals(crypto.getString("p_proof"), Bytes.hex(LanProtocol.hostProof(ticketId, secret)))
        assertTrue(LanProtocol.constantTimeEquals(keys.c2p, keys.c2p.copyOf()))
        assertFalse(LanProtocol.constantTimeEquals(keys.c2p, keys.p2c))

        val variants = fx.getJSONObject("variants")
        val offer = LanOffer.fromJson(variants.getJSONObject("offer"))!!
        assertEquals(listOf("192.168.43.1", "10.0.0.12"), offer.addrs)
        assertEquals(49152, offer.port)
        assertEquals(15000, offer.ttlMs)
        val roundTrip = LanOffer.fromJson(offer.toJson())!!
        assertEquals(offer, roundTrip)
        assertEquals(offer.hashCode(), roundTrip.hashCode())
        assertNotEquals(offer, LanOffer(listOf("10.0.0.1"), offer.port, offer.ticketId, offer.secret, offer.ttlMs))

        assertNotNull(LanOffer.fromJson(variants.getJSONObject("offer_link_local")))
        val unknown = LanOffer.fromJson(variants.getJSONObject("unknown"))
        assertNotNull(unknown)
        assertEquals(listOf("172.16.0.1"), unknown!!.addrs)

        // Default ttlMs when omitted
        val noTtl = offer.toJson().apply { remove("ttlMs") }
        assertEquals(LanProtocol.DEFAULT_TTL_MS, LanOffer.fromJson(noTtl)!!.ttlMs)

        // Invalid offers are rejected
        val validSecret = crypto.getString("secret")
        fun base() = JSONObject().put("addrs", JSONArray(listOf("192.168.1.2"))).put("port", 5000)
            .put("ticketId", "t1").put("secret", validSecret).put("ttlMs", 5000)
        assertNull(LanOffer.fromJson(JSONObject()))
        assertNull(LanOffer.fromJson(base().put("addrs", JSONArray())))
        assertNull(LanOffer.fromJson(base().put("addrs", JSONArray((1..9).map { "10.0.0.$it" }))))
        assertNull(LanOffer.fromJson(base().put("addrs", JSONArray(listOf("8.8.8.8", "100.64.0.1", "127.0.0.1")))))
        assertNotNull(LanOffer.fromJson(base().put("addrs", JSONArray(listOf("127.0.0.1"))), allowLoopback = true))
        assertNull(LanOffer.fromJson(base().put("port", 0)))
        assertNull(LanOffer.fromJson(base().put("port", 65536)))
        assertNull(LanOffer.fromJson(base().put("ticketId", "   ")))
        assertNull(LanOffer.fromJson(base().put("ticketId", "a".repeat(65))))
        assertNull(LanOffer.fromJson(base().put("secret", "%%%not-base64%%%")))
        assertNull(LanOffer.fromJson(base().put("secret", Bytes.b64url(ByteArray(16)))))
        assertNull(LanOffer.fromJson(base().put("ttlMs", 500)))
        assertNull(LanOffer.fromJson(base().put("ttlMs", 90_000)))
    }

    @Test fun addressInterfaceAndMessageAllowlists() {
        for (ip in listOf("10.0.0.1", "10.255.255.254", "172.16.0.1", "172.31.255.254", "192.168.0.1", "169.254.1.2")) {
            assertTrue(ip, LanProtocol.isAllowedAddress(ip))
        }
        for (ip in listOf("127.0.0.1", "8.8.8.8", "100.64.0.1", "172.15.0.1", "172.32.0.1", "169.254.0.0", "169.254.255.255", "010.0.0.1", "10.0.0", "10.0.0.256", "10.a.0.1", "::1")) {
            assertFalse(ip, LanProtocol.isAllowedAddress(ip))
        }
        assertTrue(LanProtocol.isAllowedAddress("127.0.0.1", allowLoopback = true))
        assertFalse(LanProtocol.isAllowedAddress("127.0.0.2", allowLoopback = true))

        for (iface in listOf("wlan0", "swlan0", "softap0", "ap0", "en0", "eth0", "bt-pan", "rndis0", "ncm0", "usb0", "p2p-wlan0-0")) {
            assertTrue(iface, LanProtocol.isAllowedInterface(iface))
        }
        for (iface in listOf("", "rmnet_data0", "ccmni0", "pdp0", "tun0", "tap0", "ppp0", "lo", "clat4", "v4-rmnet0", "ipsec0", "wwan0", "dummy0", "seth_lte0", "sit0", "gre0", "epdg0", "other0")) {
            assertFalse(iface, LanProtocol.isAllowedInterface(iface))
        }

        for (t in listOf(T.SMS_BATCH, T.CALLS_BATCH, T.CONTACTS_BATCH, T.SYNC_IDS, T.LISTS, T.SMS_SCHEDULED, T.SMS_UNREAD)) {
            assertTrue(t, LanProtocol.isAllowedBulkType(t))
            assertTrue(t, LanProtocol.isAllowedInboundType(t))
        }
        for (t in listOf(T.CALL_STATE, T.CALL_DIAL, T.AUDIO_START, T.UNPAIR, T.STATUS, Ext.LAN, Ext.TELEMETRY, Ext.TELEMETRY_DELTA)) {
            assertFalse(t, LanProtocol.isAllowedBulkType(t))
            assertFalse(t, LanProtocol.isAllowedInboundType(t))
        }
    }

    @Test fun loopbackHandshakeAndFiveThousandMessageBurst() {
        val hostStates = CopyOnWriteArrayList<LanState>()
        val host = LanHostExtension(
            addressProvider = { listOf("127.0.0.1", "8.8.8.8") },
            bindHost = "127.0.0.1",
            allowLoopback = true,
            idleTimeoutMs = 5_000,
            onStateChanged = { _, s -> hostStates += s },
        )
        val reg = ExtensionRegistry().apply { register(host); start() }
        val link = FakeLink()
        reg.peerCaps(link, JSONArray(listOf("${Ext.LAN}/1")))

        val total = 5_000
        val received = AtomicInteger(0)
        val orderOk = AtomicReference(true)
        val done = CountDownLatch(1)
        val closedBytes = AtomicLong(0L)
        val client = LanClientExtension(
            onMessage = { m ->
                val idx = received.getAndIncrement()
                if (m.t != T.SMS_BATCH || m.b.optInt("i", -1) != idx) orderOk.set(false)
                if (idx + 1 == total) done.countDown()
            },
            onStateChanged = { s, bytes -> if (s == LanState.IDLE && bytes > 0) closedBytes.set(bytes) },
            allowLoopback = true,
            idleTimeoutMs = 5_000,
        )

        val offer = host.offer(link)!!
        assertEquals(listOf("127.0.0.1"), offer.addrs)
        assertEquals(1, link.sent.size)
        client.connect(offer)
        assertTrue("host should become ready", host.prepare(link, 2_000))
        assertTrue(host.isActive(link))
        assertEquals(LanState.ACTIVE, host.state(link))
        assertTrue("prepare on active slot returns true", host.prepare(link, 100))

        // Oversized payload is rejected without breaking the lane
        assertFalse(host.trySendBulk(link, ByteArray(LanProtocol.MAX_CONTROL_BYTES + 1)))

        for (i in 0 until total) {
            val payload = Message(T.SMS_BATCH, JSONObject().put("i", i).put("more", i + 1 < total)).toJson()
            assertTrue("send $i", host.trySendBulk(link, payload))
        }
        assertTrue("all 5000 messages should arrive", done.await(15, TimeUnit.SECONDS))
        assertTrue("messages must stay ordered", orderOk.get())

        val idleLatch = CountDownLatch(1)
        client.onStateChanged = { s, bytes ->
            if (s == LanState.IDLE) {
                closedBytes.set(bytes)
                idleLatch.countDown()
            }
        }
        host.close(link)
        assertFalse(host.isActive(link))
        assertEquals(LanState.IDLE, host.state(link))
        assertTrue(idleLatch.await(3, TimeUnit.SECONDS))
        assertTrue("closedBytes=$closedBytes", closedBytes.get() > 0)
        assertTrue(hostStates.contains(LanState.CONNECTING))
        assertTrue(hostStates.contains(LanState.ACTIVE))
        assertEquals(LanState.IDLE, hostStates.last())
        reg.stop()
    }

    @Test fun rogueClientsRejectedWithoutBurningTicket() {
        val host = LanHostExtension(
            addressProvider = { listOf("127.0.0.1") },
            bindHost = "127.0.0.1",
            allowLoopback = true,
            handshakeTimeoutMs = 500,
            idleTimeoutMs = 5_000,
        )
        val reg = ExtensionRegistry().apply { register(host); start() }
        val link = FakeLink()
        reg.peerCaps(link, JSONArray(listOf("${Ext.LAN}/1")))
        val offer = host.offer(link)!!
        val keys = LanProtocol.deriveKeys(offer.ticketId, offer.secret)

        // 1. Wrong ticket proof
        Socket("127.0.0.1", offer.port).use { s ->
            val bad = SecureSession(sendKey = keys.c2p, recvKey = keys.p2c)
            s.getOutputStream().write(bad.seal(Proto.CH_FINISH, LanProtocol.clientProof("wrong", offer.secret)).encoded())
            s.soTimeout = 1_000
            assertEquals(-1, s.getInputStream().read())
        }
        // 2. Tampered ciphertext
        Socket("127.0.0.1", offer.port).use { s ->
            val ss = SecureSession(sendKey = keys.c2p, recvKey = keys.p2c)
            val wire = ss.seal(Proto.CH_FINISH, LanProtocol.clientProof(offer.ticketId, offer.secret)).encoded()
            wire[wire.lastIndex] = (wire.last().toInt() xor 0xFF).toByte()
            s.getOutputStream().write(wire)
            s.soTimeout = 1_000
            assertEquals(-1, s.getInputStream().read())
        }
        // 3. Zero-length record
        Socket("127.0.0.1", offer.port).use { s ->
            s.getOutputStream().write(byteArrayOf(0, 0))
            s.soTimeout = 1_000
            assertEquals(-1, s.getInputStream().read())
        }
        // 4. Wrong channel (CH_CONTROL instead of CH_FINISH)
        Socket("127.0.0.1", offer.port).use { s ->
            val ss = SecureSession(sendKey = keys.c2p, recvKey = keys.p2c)
            s.getOutputStream().write(ss.seal(Proto.CH_CONTROL, LanProtocol.clientProof(offer.ticketId, offer.secret)).encoded())
            s.soTimeout = 1_000
            assertEquals(-1, s.getInputStream().read())
        }
        // 5. Legitimate client still succeeds with the same offer
        val got = CountDownLatch(1)
        val client = LanClientExtension(onMessage = { got.countDown() }, allowLoopback = true)
        client.connect(offer)
        assertTrue(host.prepare(link, 2_000))
        assertTrue(host.trySendBulk(link, Message(T.SMS_BATCH, JSONObject().put("more", false)).toJson()))
        assertTrue(got.await(2, TimeUnit.SECONDS))
        client.close()
        host.close(link)
    }

    @Test fun clientRejectsBadHostProofReplayAndDisallowedTypes() {
        val secret = ByteArray(32) { (it + 1).toByte() }
        val ticket = "t-sec"
        val keys = LanProtocol.deriveKeys(ticket, secret)

        fun runRogueHost(sendAfterFinish: (Socket, SecureSession, Record) -> Unit): List<Message> {
            val delivered = CopyOnWriteArrayList<Message>()
            val idle = CountDownLatch(1)
            val srv = ServerSocket(0, 1, InetAddress.getByName("127.0.0.1"))
            val offer = LanOffer(listOf("127.0.0.1"), srv.localPort, ticket, secret)
            val client = LanClientExtension(
                onMessage = { delivered += it },
                onStateChanged = { s, _ -> if (s == LanState.IDLE) idle.countDown() },
                allowLoopback = true,
                handshakeTimeoutMs = 500,
                idleTimeoutMs = 2_000,
            )
            client.connect(offer)
            srv.accept().use { sock ->
                val ss = SecureSession(sendKey = keys.p2c, recvKey = keys.c2p)
                val reader = RecordReader()
                val req = LanProtocol.readOneRecord(sock.getInputStream(), reader, System.nanoTime() / 1_000_000L + 1_000, 256) { System.nanoTime() / 1_000_000L }
                sendAfterFinish(sock, ss, req)
            }
            assertTrue(idle.await(3, TimeUnit.SECONDS))
            srv.close()
            client.close()
            return delivered
        }

        // Wrong host proof
        val badProof = runRogueHost { sock, ss, _ ->
            sock.getOutputStream().write(ss.seal(Proto.CH_FINISH, ByteArray(32)).encoded())
            sock.getOutputStream().flush()
        }
        assertTrue(badProof.isEmpty())

        // Valid finish + disallowed call.state -> dropped
        val disallowed = runRogueHost { sock, ss, _ ->
            sock.getOutputStream().write(ss.seal(Proto.CH_FINISH, LanProtocol.hostProof(ticket, secret)).encoded())
            sock.getOutputStream().write(ss.seal(Proto.CH_CONTROL, Message(T.CALL_STATE, JSONObject()).toJson()).encoded())
            sock.getOutputStream().flush()
        }
        assertTrue(disallowed.isEmpty())

        // Valid finish + valid sms.batch + replayed ctr=1 -> only 1 delivered
        val replayed = runRogueHost { sock, ss, _ ->
            sock.getOutputStream().write(ss.seal(Proto.CH_FINISH, LanProtocol.hostProof(ticket, secret)).encoded())
            val first = ss.seal(Proto.CH_CONTROL, Message(T.SMS_BATCH, JSONObject().put("more", false)).toJson()).encoded()
            sock.getOutputStream().write(first)
            sock.getOutputStream().write(first) // replay ctr=1
            sock.getOutputStream().flush()
        }
        assertEquals(1, replayed.size)
    }

    @Test fun eligibilityTimeoutMultiIpRaceResetAndIdleAutoClose() {
        val host = LanHostExtension(
            addressProvider = { listOf("127.0.0.1") },
            bindHost = "127.0.0.1",
            allowLoopback = true,
            idleTimeoutMs = 150,
        )
        val reg = ExtensionRegistry().apply { register(host); start() }

        // Dry, inCall, and unnegotiated links are ineligible
        val dryLink = FakeLink(dry = true)
        reg.peerCaps(dryLink, JSONArray(listOf("${Ext.LAN}/1")))
        assertNull(host.offer(dryLink))

        val callLink = FakeLink(inCall = true)
        reg.peerCaps(callLink, JSONArray(listOf("${Ext.LAN}/1")))
        assertNull(host.offer(callLink))

        val noCap = FakeLink()
        assertNull(host.offer(noCap))
        assertFalse(host.prepare(noCap, 50))

        // C->P request receives re reply; messages with ticketId or re are ignored
        val link = FakeLink()
        reg.peerCaps(link, JSONArray(listOf("${Ext.LAN}/1")))
        assertTrue(reg.route(link, Message(Ext.LAN, JSONObject().put("ticketId", "x"))))
        assertEquals(0, link.sent.size)
        assertTrue(reg.route(link, Message(Ext.LAN, JSONObject(), id = 77)))
        assertEquals(1, link.sent.size)
        assertEquals(77, link.sent[0].re)
        val offer = LanOffer.fromJson(link.sent[0].b, allowLoopback = true)!!
        assertArrayEquals(Bytes.unb64url(link.sent[0].b.getString("secret")), offer.secret)

        // Client ignores offer when inCall == true
        val clientReg = ExtensionRegistry()
        val client = LanClientExtension(allowLoopback = true, connectTimeoutMs = 200, idleTimeoutMs = 150)
        clientReg.register(client); clientReg.start()
        val clientLink = FakeLink(inCall = true)
        clientReg.peerCaps(clientLink, JSONArray(listOf("${Ext.LAN}/1")))
        clientReg.route(clientLink, link.sent[0])
        assertEquals(LanState.IDLE, client.state)

        // Multi-IP race: slow blackhole RFC1918 + fast 127.0.0.1 -> connects immediately
        val clientIdle = CountDownLatch(1)
        client.onStateChanged = { s, _ -> if (s == LanState.IDLE) clientIdle.countDown() }
        client.connect(LanOffer(listOf("10.255.255.1", "127.0.0.1"), offer.port, offer.ticketId, offer.secret, offer.ttlMs))
        assertTrue(host.prepare(link, 1_500))

        // Idle auto-close closes both host and client cleanly
        assertTrue(clientIdle.await(2, TimeUnit.SECONDS))
        val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(2)
        while (host.isActive(link) && System.nanoTime() < deadline) Thread.sleep(20)
        assertFalse(host.isActive(link))

        // Closed port -> immediate fallback to IDLE
        val failIdle = CountDownLatch(1)
        client.onStateChanged = { s, _ -> if (s == LanState.IDLE) failIdle.countDown() }
        client.connect(LanOffer(listOf("127.0.0.1"), closedLocalPort(), offer.ticketId, offer.secret, 5000))
        assertTrue(failIdle.await(2, TimeUnit.SECONDS))

        // Mid-stream TCP RST -> host trySendBulk returns false so caller re-queues onto BLE
        val offer2 = host.offer(link)!!
        val keys2 = LanProtocol.deriveKeys(offer2.ticketId, offer2.secret)
        val raw = Socket("127.0.0.1", offer2.port).apply { setSoLinger(true, 0); soTimeout = 1_000 }
        val cs = SecureSession(sendKey = keys2.c2p, recvKey = keys2.p2c)
        raw.getOutputStream().write(cs.seal(Proto.CH_FINISH, LanProtocol.clientProof(offer2.ticketId, offer2.secret)).encoded())
        LanProtocol.readOneRecord(raw.getInputStream(), RecordReader(), System.nanoTime() / 1_000_000L + 1_000, 256) { System.nanoTime() / 1_000_000L }
        assertTrue(host.prepare(link, 1_000))
        raw.close() // sends TCP RST because SO_LINGER=0
        val big = ByteArray(16_384) { 0x41 }
        var failed = false
        for (attempt in 0 until 64) {
            if (!host.trySendBulk(link, big)) { failed = true; break }
            Thread.sleep(10)
        }
        assertTrue("trySendBulk must report false after RST for BLE fallback", failed)
        assertFalse(host.isActive(link))

        // Client request helper + onLink(false)
        clientLink.inCall = false
        val session = clientReg.sessionsForTest(client, clientLink)
        if (session != null) assertNotNull(client.request(session))
        client.onLink(ExtensionSession(clientReg, client, clientLink), false)
        clientReg.stop()
        reg.stop()
    }
}

private fun ExtensionRegistry.sessionsForTest(ext: TetherExtension, link: ExtensionLink): ExtensionSession? =
    ExtensionSession(this, ext, link).takeIf { it.version != null }
