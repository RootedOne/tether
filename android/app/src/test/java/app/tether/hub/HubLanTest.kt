package app.tether.hub

import app.tether.core.Ext
import app.tether.core.Message
import app.tether.core.T
import app.tether.core.ext.LanProtocol
import app.tether.screens.ScreenRunner
import org.json.JSONArray
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

@RunWith(ScreenRunner::class)
class HubLanTest {
    private val app get() = Phone.app

    @Before fun setUp() {
        Phone.reset()
        app.hub.extensions.start()
    }

    @After fun tearDown() = Phone.tearDown()

    @Test fun statusAdvertisesLanCapAndAddressesExcludeLoopback() {
        assertNotNull(app.hub.lan)
        for (ip in app.hub.lanAddresses()) {
            assertTrue("unexpected ip: $ip", LanProtocol.isAllowedAddress(ip, allowLoopback = false))
            assertFalse(ip.startsWith("127."))
        }
        val c = FakeClient(app).connect()
        try {
            val status = c.await(T.STATUS)
            val caps = status.b.getJSONArray(Ext.CAPS).let { a -> (0 until a.length()).map { a.getString(it) } }
            assertTrue(caps.toString(), "${Ext.LAN}/1" in caps)
        } finally {
            c.close()
        }
        val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(2)
        while (app.hub.conns.isNotEmpty() && System.nanoTime() < deadline) Thread.sleep(10)
    }

    @Test fun connectionBulkSinkRoutesBulkOnlyAndFallsBackLosslesslyToBle() {
        val c = FakeClient(app, transportLabel = "l2cap").connect()
        try {
            c.await(T.STATUS)
            c.send(T.SYNC, JSONObject().put("sms", Long.MAX_VALUE / 2).put("calls", Long.MAX_VALUE / 2)
                .put("contacts", app.contacts.version()).put(Ext.CAPS, JSONArray().put("${Ext.LAN}/1")))
            c.await(T.SMS_UNREAD)
            c.clear()

            val conn = app.hub.conns.first { it.isUp }
            val offloaded = CopyOnWriteArrayList<String>()
            var accept = true
            conn.bulkSink = { payload ->
                if (!accept) false else {
                    offloaded += Message.parse(payload).t
                    true
                }
            }

            // Bulk-eligible sms.batch routes to LAN sink
            conn.send(Message(T.SMS_BATCH, JSONObject().put("items", JSONArray()).put("more", true)), bulk = true)
            assertEquals(listOf(T.SMS_BATCH), offloaded)

            // Non-bulk / urgent / call / telemetry / extension messages stay strictly on BLE
            conn.send(Message(T.CALL_STATE, JSONObject().put("cid", "c1").put("state", "ringing")), bulk = true)
            conn.send(Message(T.STATUS, JSONObject()), bulk = true)
            conn.send(Message(Ext.TELEMETRY_DELTA, JSONObject().put("seq", 1).put("ts", 1)), bulk = true)
            assertEquals(listOf(T.SMS_BATCH), offloaded)
            c.await(T.CALL_STATE)
            c.await(T.STATUS)
            c.await(Ext.TELEMETRY_DELTA)

            // Simulated TCP failure -> bulkSink returns false -> exact frame falls back losslessly onto BLE
            accept = false
            conn.send(Message(T.SMS_BATCH, JSONObject().put("items", JSONArray()).put("more", false).put("seq", 42)), bulk = true)
            val fallback = c.await(T.SMS_BATCH) { it.b.optInt("seq") == 42 }
            assertEquals(42, fallback.b.getInt("seq"))
            assertEquals(listOf(T.SMS_BATCH), offloaded)

            // Telemetry queued on BLE does not block LAN bulk offload; queued sms.batch does preserve FIFO
            val hold = CountDownLatch(1)
            val paused = CountDownLatch(1)
            c.pipe.beforeWrite = {
                c.pipe.beforeWrite = null
                paused.countDown()
                hold.await(5, TimeUnit.SECONDS)
            }
            conn.send(Message(T.STATUS, JSONObject())) // blocks writerLoop on beforeWrite
            assertTrue(paused.await(2, TimeUnit.SECONDS))
            conn.send(Message(Ext.TELEMETRY_DELTA, JSONObject().put("seq", 2).put("ts", 2)), bulk = true)
            accept = true
            conn.send(Message(T.CALLS_BATCH, JSONObject().put("items", JSONArray()).put("more", false)), bulk = true)
            assertEquals(listOf(T.SMS_BATCH, T.CALLS_BATCH), offloaded)

            // Now queue one sms.batch on BLE and flip accept=true: next sms.batch must wait on BLE to keep FIFO
            accept = false
            conn.send(Message(T.SMS_BATCH, JSONObject().put("items", JSONArray()).put("more", true).put("seq", 99)), bulk = true)
            accept = true
            conn.send(Message(T.SMS_BATCH, JSONObject().put("items", JSONArray()).put("more", false).put("seq", 100)), bulk = true)
            assertEquals(listOf(T.SMS_BATCH, T.CALLS_BATCH), offloaded)
            hold.countDown()
            c.await(T.SMS_BATCH) { it.b.optInt("seq") == 100 }

            c.close()
            val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(2)
            while (conn.bulkSink != null && System.nanoTime() < deadline) Thread.sleep(10)
            assertNull(conn.bulkSink)
        } finally {
            c.close()
        }
    }
}
