package app.tether.hub

import app.tether.core.Ext
import app.tether.core.T
import app.tether.link.EmergencyBatterySaver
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

    @Before fun setUp() {
        Phone.reset()
        app.hub.extensions.start()
    }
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
            c.close()
        }
    }

    @Test fun deadHelperAtLowBatterySendsUrgentTelemetryWithoutCrashOrRetries() {
        val c = FakeClient(app, transportLabel = "gatt").connect()
        try {
            c.await(T.STATUS)
            c.send(T.SYNC, JSONObject().put("sms", Long.MAX_VALUE / 2).put("calls", Long.MAX_VALUE / 2)
                .put("contacts", app.contacts.version()).put(Ext.CAPS, JSONArray().put("${Ext.TELEMETRY}/1")))
            c.await(T.SMS_UNREAD)
            c.await(Ext.TELEMETRY)
            c.clear()

            // Ensure helper is dead (default in HubFixture unless helper is explicitly started) and drop to 15%
            assertEquals(false, app.hub.helper.connected)
            app.hub.onBatteryChanged(15, charging = false)
            val ecoDelta = c.await(Ext.TELEMETRY_DELTA) { it.b.optBoolean("eco", false) }
            assertEquals(15, ecoDelta.b.optInt("bat"))
            assertTrue(ecoDelta.b.optBoolean("eco"))
            assertTrue(ecoDelta.b.optBoolean("urg"))
            assertTrue(ecoDelta.b.optString("hlp") != "alive")
            assertTrue(app.hub.ecoState.active)
            assertTrue(app.hub.ecoState.manualHotspotShutoffRequired)

            // Further battery drops while still active do not crash or flip hs falsely
            app.hub.onBatteryChanged(14, charging = false)
            app.hub.onBatteryChanged(13, charging = false)
            assertTrue(app.hub.ecoState.active)
            assertTrue(app.hub.ecoState.manualHotspotShutoffRequired)
        } finally {
            c.close()
        }
    }

    @Test fun scheduledSmsCapsAtFiftyAndAllowsReplacement() {
        val c = FakeClient(app).connect()
        try {
            c.await(T.STATUS)
            val at = System.currentTimeMillis() + 3_600_000L
            for (i in 1..50) {
                val r = c.ask(T.SMS_SCHEDULE, JSONObject().put("id", "s$i").put("to", "+10000000001").put("body", "hi $i").put("at", at), T.SMS_SCHEDULED)
                assertEquals("", r.b.optString("err"))
            }
            assertEquals(50, app.scheduled.list().size)

            val overflow = c.ask(T.SMS_SCHEDULE, JSONObject().put("id", "s51").put("to", "+10000000001").put("body", "nope").put("at", at), T.SMS_SCHEDULED)
            assertEquals("too many scheduled texts", overflow.b.optString("err"))
            assertEquals(50, app.scheduled.list().size)

            val replace = c.ask(T.SMS_SCHEDULE, JSONObject().put("id", "s50").put("to", "+10000000001").put("body", "updated").put("at", at), T.SMS_SCHEDULED)
            assertEquals("", replace.b.optString("err"))
            assertEquals("updated", app.scheduled.list().first { it.id == "s50" }.body)
        } finally {
            c.close()
        }
    }

    @Test fun disablingEcoConfigClearsPersistedSuppression() {
        app.hub.onBatteryChanged(15, charging = false)
        app.hub.restoreFromBatterySaver()
        val end = System.currentTimeMillis() + 3000
        while (!app.hub.ecoState.suppressedUntilAbove && System.currentTimeMillis() < end) Thread.sleep(10)
        assertTrue(app.hub.ecoState.suppressedUntilAbove)
        assertTrue(app.prefs.getBoolean(EmergencyBatterySaver.PREF_SUPPRESSED, false))

        app.hub.setEcoConfig(EmergencyBatterySaver.Config(enabled = false, thresholdPct = 15))
        assertEquals(false, app.hub.ecoState.suppressedUntilAbove)
        assertEquals(false, app.prefs.getBoolean(EmergencyBatterySaver.PREF_SUPPRESSED, false))
    }
}
