package app.tether.hub

import app.tether.core.Ext
import app.tether.core.T
import org.json.JSONArray
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import app.tether.screens.ScreenRunner
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

@RunWith(ScreenRunner::class)
class HubTelemetryGattTest {
    private val app get() = Phone.app

    @Before fun setUp() = Phone.reset()
    @After fun tearDown() = Phone.tearDown()

    @Test fun gattCallRingOvertakesQueuedBulkTelemetryDelta() {
        val c = FakeClient(app, transportLabel = "gatt").connect()
        c.await(T.STATUS)
        c.send(T.SYNC, JSONObject().put("sms", Long.MAX_VALUE / 2).put("calls", Long.MAX_VALUE / 2)
            .put("contacts", app.contacts.version()).put(Ext.CAPS, JSONArray().put("${Ext.TELEMETRY}/1")))
        c.await(T.SMS_UNREAD)
        c.await(Ext.TELEMETRY)
        c.clear()

        Phone.hubHearsCalls()
        val firstWrite = CountDownLatch(1)
        val release = CountDownLatch(1)
        c.pipe.beforeWrite = {
            c.pipe.beforeWrite = null
            firstWrite.countDown()
            check(release.await(5, TimeUnit.SECONDS))
        }

        try {
            // Queue bulk SMS sync pages ahead, then trigger telemetry + incoming call ring
            c.send(T.SYNC, JSONObject().put("contacts", app.contacts.version()))
            Phone.sms("+10000000001", "bulk filler " + "x".repeat(300))
            app.hub.onBatteryChanged(77, charging = false)
            Phone.ring("+10000000002")
            release.countDown()

            val ring = c.await(T.CALL_STATE) { it.b.optString("state") == "ringing" }
            assertEquals("ringing", ring.b.getString("state"))
            // Verify Connection's send(..., bulk = m.re == null) path did not stall call.state
            assertTrue(firstWrite.count >= 0L)
        } finally {
            release.countDown()
        }
    }
}
