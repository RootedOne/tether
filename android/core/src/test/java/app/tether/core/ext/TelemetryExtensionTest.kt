package app.tether.core.ext

import app.tether.core.Ext
import app.tether.core.Message
import org.json.JSONObject
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

class TelemetryExtensionTest {
    private class FakeLink(
        override val transport: String = "l2cap",
        override var inCall: Boolean = false,
        override var dry: Boolean = false,
    ) : ExtensionLink {
        override val peerName = "Test iPhone"
        override val peerKind = "iphone"
        val sent = ArrayList<Message>()
        override fun send(m: Message): Boolean {
            sent += m
            return true
        }
    }

    private fun fixtureVariants(ext: String): JSONObject {
        val dir = File(javaClass.classLoader!!.getResource("fixtures")!!.toURI())
        return JSONObject(File(dir, "$ext.json").readText()).getJSONObject("variants")
    }

    @Test fun canonicalBytesMatchSharedGoldenFixtures() {
        val fullObj = fixtureVariants(Ext.TELEMETRY).getJSONObject("full")
        val fullDelta = TelemetryDelta.fromJson(fullObj)!!
        val fullBytes = fullDelta.canonicalBytes().toString(Charsets.UTF_8)
        assertEquals(
            """{"bat":82,"chg":true,"eco":false,"ecoTh":15,"hlp":"alive","hs":true,"seq":1,"sims":[{"cr":"همراه اول","nt":"5G","sg":4,"sl":0,"sv":"in"},{"cr":"Irancell","nt":"LTE","sg":3,"sl":1,"sv":"in"}],"ts":1763800000000,"vpn":false}""",
            fullBytes,
        )

        val rebootObj = fixtureVariants(Ext.TELEMETRY).getJSONObject("reboot")
        val rebootBytes = TelemetryDelta.fromJson(rebootObj)!!.canonicalBytes().toString(Charsets.UTF_8)
        assertEquals(
            """{"bat":64,"chg":false,"eco":false,"ecoTh":15,"hlp":"dead_after_reboot","hs":false,"seq":2,"sims":[{"cr":"IR-MCI","nt":"LTE","sg":3,"sl":0,"sv":"in"}],"ts":1763800010000,"urg":true,"vpn":false}""",
            rebootBytes,
        )

        val deltaObj = fixtureVariants(Ext.TELEMETRY_DELTA).getJSONObject("delta")
        val deltaBytes = TelemetryDelta.fromJson(deltaObj)!!.canonicalBytes().toString(Charsets.UTF_8)
        assertEquals(
            """{"bat":81,"seq":2,"sims":[{"cr":"همراه اول","nt":"5G","sg":2,"sl":0,"sv":"in"},{"cr":"Irancell","nt":"LTE","sg":3,"sl":1,"sv":"in"}],"ts":1763800006000}""",
            deltaBytes,
        )

        // Unknown fields in future variants are ignored without throwing
        val unknownObj = fixtureVariants(Ext.TELEMETRY).getJSONObject("unknown")
        val parsedUnknown = TelemetryDelta.fromJson(unknownObj)
        assertNotNull(parsedUnknown)
        assertEquals(50, parsedUnknown?.bat)
        assertEquals(HelperHealthState.STOPPED, parsedUnknown?.hlp)
    }

    @Test fun diffAndApplyPreservesUnchangedFields() {
        val base = TelemetryState(
            sims = listOf(SimTelemetry(0, 4, "IR-MCI", "5G", "in")),
            bat = 80, chg = false, hs = true, vpn = false,
            hlp = HelperHealthState.ALIVE, eco = false, ecoTh = 15,
        )
        assertNull(base.diff(base, seq = 2, ts = 1000L))

        val next = base.copy(bat = 79, hs = false)
        val delta = next.diff(base, seq = 2, ts = 2000L)!!
        assertEquals(79, delta.bat)
        assertEquals(false, delta.hs)
        assertNull(delta.sims)
        assertNull(delta.chg)
        assertNull(delta.vpn)
        assertEquals(next, base.apply(delta))
    }

    @Test fun throttleDebouncesNormalUpdatesAndBypassesForUrgentTriggers() {
        var now = 10_000L
        val throttle = TelemetryThrottle(minIntervalMs = 5_000L) { now }
        val initial = TelemetryState(bat = 80, chg = false, hs = true, hlp = HelperHealthState.ALIVE, eco = false, ecoTh = 15)

        val d1 = throttle.evaluate(initial) as TelemetryThrottle.Decision.Send
        assertEquals(Ext.TELEMETRY, d1.type)
        assertEquals(1, d1.delta.seq)

        // Within 5s window -> deferred
        now = 12_000L
        val d2 = throttle.evaluate(initial.copy(bat = 79))
        assertTrue(d2 is TelemetryThrottle.Decision.Defer)
        assertTrue(throttle.hasPending())

        // No-op clears pending
        val noop = throttle.evaluate(initial)
        assertTrue(noop is TelemetryThrottle.Decision.Skip)
        assertFalse(throttle.hasPending())

        // At 5s boundary -> delta emitted
        now = 15_000L
        val d3 = throttle.evaluate(initial.copy(bat = 78)) as TelemetryThrottle.Decision.Send
        assertEquals(Ext.TELEMETRY_DELTA, d3.type)
        assertEquals(2, d3.delta.seq)
        assertEquals(78, d3.delta.bat)

        // Urgent trigger (helper died after reboot) at +500ms bypasses 5s debounce
        now = 15_500L
        val d4 = throttle.evaluate(initial.copy(bat = 78, hlp = HelperHealthState.DEAD_AFTER_REBOOT)) as TelemetryThrottle.Decision.Send
        assertEquals(Ext.TELEMETRY_DELTA, d4.type)
        assertEquals(true, d4.delta.urg)
        assertEquals(HelperHealthState.DEAD_AFTER_REBOOT, d4.delta.hlp)

        // Low battery threshold <= ecoTh while discharging also bypasses debounce
        now = 16_000L
        val d5 = throttle.evaluate(initial.copy(bat = 15, eco = true, ecoTh = 15, hlp = HelperHealthState.DEAD_AFTER_REBOOT)) as TelemetryThrottle.Decision.Send
        assertEquals(true, d5.delta.urg)
        assertEquals(true, d5.delta.eco)
    }

    @Test fun gattInCallDefersNonUrgentTelemetryUntilCallEnds() {
        var now = 20_000L
        var state = TelemetryState(bat = 70, chg = false, hlp = HelperHealthState.ALIVE, eco = false, ecoTh = 15)
        val ext = TelemetryExtension(snapshotProvider = { state }, clock = { now }, minIntervalMs = 5_000L)
        val reg = ExtensionRegistry().apply { register(ext); start() }
        val link = FakeLink(transport = "gatt", inCall = false)
        reg.peerCaps(link, org.json.JSONArray(listOf("${Ext.TELEMETRY}/1")))
        assertEquals(1, link.sent.size)
        assertEquals(Ext.TELEMETRY, link.sent.single().t)

        // Enter GATT call: normal battery tick is deferred
        link.inCall = true
        now = 26_000L
        state = state.copy(bat = 69)
        ext.notifyChanged(urgent = false)
        assertEquals(1, link.sent.size)

        // Urgent trigger still emits (and compact < MAX_BYTES_IN_CALL)
        now = 27_000L
        state = state.copy(hlp = HelperHealthState.DEAD_AFTER_REBOOT)
        ext.notifyChanged(urgent = true)
        assertEquals(2, link.sent.size)
        assertTrue(link.sent[1].toJson().size < Ext.MAX_BYTES_IN_CALL)

        // Call ends + another normal change flushes on flushPending
        link.inCall = false
        now = 33_000L
        state = state.copy(bat = 68)
        ext.notifyChanged(urgent = false)
        assertEquals(3, link.sent.size)
        assertEquals(Ext.TELEMETRY_DELTA, link.sent[2].t)
    }

    @Test fun dryLinkDoesNotPushUnsolicitedButRepliesToRequests() {
        var now = 1_000L
        val ext = TelemetryExtension(
            snapshotProvider = { TelemetryState(bat = 90, hlp = HelperHealthState.ALIVE) },
            clock = { now },
        )
        val reg = ExtensionRegistry().apply { register(ext); start() }
        val dryLink = FakeLink(dry = true)
        reg.peerCaps(dryLink, org.json.JSONArray(listOf("${Ext.TELEMETRY}/1")))
        assertEquals(0, dryLink.sent.size)

        assertTrue(reg.route(dryLink, Message(Ext.TELEMETRY, JSONObject(), id = 42)))
        assertEquals(1, dryLink.sent.size)
        assertEquals(42, dryLink.sent.single().re)
        assertEquals(90, dryLink.sent.single().b.getInt("bat"))
    }

    @Test fun malformedPayloadsNeverCrashOrThrow() {
        val cases = listOf(
            JSONObject(),
            JSONObject("""{"seq":0,"ts":123}"""),
            JSONObject("""{"seq":-5,"ts":123,"bat":"nan"}"""),
            JSONObject("""{"seq":"bad","ts":"nope","sims":"bad","hlp":"bogus"}"""),
            JSONObject("""{"seq":1,"ts":123,"sims":[123,{"sl":99,"sg":200,"cr":"X"}],"bat":999,"hlp":42}"""),
        )
        for (obj in cases) {
            val d = TelemetryDelta.fromJson(obj)
            if (obj.opt("seq") as? Number != null && (obj.opt("seq") as Number).toInt() >= 1 && obj.opt("ts") is Number) {
                assertNotNull(d)
                d!!.canonicalBytes()
            } else {
                assertNull(d)
            }
        }
        val ext = TelemetryExtension(snapshotProvider = { TelemetryState(bat = 50) })
        val reg = ExtensionRegistry().apply { register(ext); start() }
        val link = FakeLink()
        // Sending malformed bodies on the wire must not disable the extension or throw
        assertTrue(reg.route(link, Message(Ext.TELEMETRY_DELTA, JSONObject("""{"seq":-1}"""))))
        assertTrue(reg.route(link, Message(Ext.TELEMETRY, JSONObject("""{"bat":"bad"}"""))))
        assertEquals(0, link.sent.size)
        // Compact status fits within MAX_STATUS_BYTES and canonicalBytes match
        val st = ext.status()
        assertNull(st)
        val bytes1 = TelemetryDelta(seq = 1, ts = 100L, bat = 50).canonicalBytes()
        val bytes2 = TelemetryDelta(seq = 1, ts = 100L, bat = 50).canonicalBytes()
        assertArrayEquals(bytes1, bytes2)
    }

    @Test fun simTelemetryNormalizesServiceStates() {
        for ((wire, expected) in listOf("in" to "in", "out" to "out", "none" to "out", "emergency" to "emergency", "off" to "off", "bogus" to null)) {
            val sim = SimTelemetry.fromJson(JSONObject().put("sl", 0).put("sg", 3).put("cr", "MCI").put("sv", wire))
            assertNotNull(sim)
            assertEquals("wire=$wire", expected, sim!!.sv)
        }
    }
}
