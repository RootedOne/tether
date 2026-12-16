package app.tether.client

import app.tether.client.ext.clientExtensions
import app.tether.client.model.ClientState
import app.tether.client.model.Problem
import app.tether.core.Ext
import app.tether.core.P256
import app.tether.core.ScheduleValidator
import app.tether.core.T
import app.tether.core.ext.ExtensionRegistry
import app.tether.core.ext.HelperHealthState
import app.tether.core.ext.LanState
import app.tether.core.ext.SimTelemetry
import app.tether.core.ext.TelemetryClientExtension
import app.tether.core.ext.TelemetryDelta
import app.tether.core.ext.TelemetryExtension
import app.tether.core.ext.TelemetryState
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class TelemetryClientIntegrationTest {
    @Test fun syncAnnouncesTelemetryCapAndMergesHostSnapshotAndDeltas() {
        var hostSnap = TelemetryState(
            sims = listOf(SimTelemetry(0, 4, "IR-MCI", "LTE", "in"), SimTelemetry(1, 3, "Irancell", "5G", "out")),
            bat = 78, chg = false, hs = true, vpn = true, hlp = HelperHealthState.ALIVE, eco = false, ecoTh = 15,
        )
        val hostTel = TelemetryExtension(snapshotProvider = { hostSnap }, clock = { 10_000L })
        val phone = FakePhone().apply {
            extensions = ExtensionRegistry().apply { register(hostTel); start() }
        }
        lateinit var client: TestClient
        val clientTel = TelemetryClientExtension { snap, _ -> client.state.updateTelemetry(snap) }
        val reg = ExtensionRegistry().apply {
            clientExtensions(clientTel).forEach(::register)
            start()
        }
        client = TestClient(phone, extensions = reg)
        phone.paired += P256.encode(client.key.public)
        client.connect()

        val sync = phone.got.last { it.t == T.SYNC }
        val caps = sync.b.getJSONArray(Ext.CAPS).let { a -> (0 until a.length()).map { a.getString(it) } }
        assertTrue(caps.toString(), "${Ext.TELEMETRY}/1" in caps)
        assertTrue(caps.toString(), "${Ext.LAN}/1" in caps)
        assertTrue(caps.toString(), "x.tether.echo/1" in caps)

        phone.send(T.STATUS, JSONObject().put("defaultSub", 2).put("sims", JSONArray()
            .put(JSONObject().put("slot", 0).put("sub", 2).put("name", "SIM 1").put("carrier", "Old").put("signal", 1).put("service", "in"))
            .put(JSONObject().put("slot", 1).put("sub", 3).put("name", "SIM 2").put("carrier", "Irancell").put("signal", 3).put("service", "none"))))
        client.pump()

        assertEquals(78 to false, client.state.effectiveBattery)
        assertEquals(true, client.state.effectiveHotspot)
        assertEquals(true, client.state.effectiveVpn)
        assertFalse(client.state.helperOffline)
        val sims = client.state.mergedSims
        assertEquals(2, sims.size)
        assertEquals("IR-MCI", sims[0].carrier)
        assertEquals(4, sims[0].signal)
        assertTrue(sims[0].hasService)
        assertEquals("out", sims[1].service)
        assertEquals(0, sims[1].signal)
        assertFalse(sims[1].hasService)

        // Urgent eco + helper dead delta propagates and clears on disconnect/wipe.
        hostSnap = hostSnap.copy(bat = 14, hs = false, eco = true, hlp = HelperHealthState.DEAD_AFTER_REBOOT)
        hostTel.notifyChanged(urgent = true)
        client.pump()
        assertEquals(14 to false, client.state.effectiveBattery)
        assertEquals(false, client.state.effectiveHotspot)
        assertTrue(client.state.ecoActive)
        assertTrue(client.state.helperOffline)
        assertEquals(HelperHealthState.DEAD_AFTER_REBOOT, client.state.helperHealth)

        // Delta omitting sv keeps underlying "none" service out of service with zero signal.
        client.state.updateTelemetry(TelemetryState(
            sims = listOf(SimTelemetry(1, 4, "Irancell", "LTE", null), SimTelemetry(2, 2, "Rightel", "4G", "emergency")),
        ))
        val after = client.state.mergedSims
        assertEquals(0, after.first { it.slot == 1 }.signal)
        assertFalse(after.first { it.slot == 1 }.hasService)
        assertEquals(0, after.first { it.slot == 2 }.signal)

        client.state.updateLan(LanState.CONNECTING)
        assertEquals(LanState.CONNECTING, client.state.lanState)
        client.state.updateLan(LanState.ACTIVE, 12_345L)
        assertEquals(LanState.ACTIVE, client.state.lanState)
        assertEquals(12_345L, client.state.lanSyncBytes)
        client.state.linkDown()
        assertNull(client.state.telemetry)
        assertEquals(LanState.IDLE, client.state.lanState)
        assertEquals(0L, client.state.lanSyncBytes)
        client.state.updateTelemetry(TelemetryDelta(1, 100L, bat = 50).toState())
        client.state.updateLan(LanState.ACTIVE, 99L)
        client.state.wipe()
        assertNull(client.state.telemetry)
        assertEquals(LanState.IDLE, client.state.lanState)
        assertEquals(0L, client.state.lanSyncBytes)
    }

    @Test fun scheduleValidationMatchesHostAndIosBounds() {
        val link = ClientStateTest.FakeLink()
        val fx = TestEffects()
        val s = ClientState(link, fx)
        s.received(T.STATUS, JSONObject().put("sims", JSONArray()).put("tools", JSONObject().put("schedule", true)), null)

        assertFalse(s.schedule("   ", "hi", fx.clock + 120_000, null))
        assertEquals(Problem.SCHEDULE_EMPTY_RECIPIENT, s.problem?.kind)

        assertFalse(s.schedule("+10000000001", "a".repeat(5_001), fx.clock + 120_000, null))
        assertEquals(Problem.SCHEDULE_BODY_TOO_LONG, s.problem?.kind)

        assertFalse(s.schedule("+10000000001", "hi", fx.clock + 30_000, null))
        assertEquals(Problem.SCHEDULE_IN_PAST, s.problem?.kind)

        assertFalse(s.schedule("+10000000001", "hi", fx.clock + ScheduleValidator.MAX_LEAD_MS + 1_000, null))
        assertEquals(Problem.SCHEDULE_TOO_FAR, s.problem?.kind)

        for (i in 1..ScheduleValidator.MAX_PENDING) {
            assertTrue("item $i", s.schedule("+10000000001", "msg $i", fx.clock + 120_000 + i * 1_000L, null, id = "id-$i"))
        }
        assertFalse(s.schedule("+10000000001", "overflow", fx.clock + 900_000, null, id = "id-51"))
        assertEquals(Problem.SCHEDULE_QUEUE_FULL, s.problem?.kind)

        // Same-id replacement is permitted at cap.
        assertTrue(s.schedule("+10000000001", "updated", fx.clock + 900_000, null, id = "id-1"))
        assertEquals(50, s.scheduled.size)
        assertEquals("updated", s.scheduled.first { it.id == "id-1" }.body)
    }
}
