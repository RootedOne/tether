package app.tether.core.ext

import app.tether.core.Ext
import app.tether.core.Message
import app.tether.core.T
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class TelemetryClientExtensionTest {
    private class FakeLink : ExtensionLink {
        override val peerName = "Phone"
        override val peerKind = "phone"
        override val transport = "l2cap"
        val sent = mutableListOf<Message>()
        override fun send(m: Message): Boolean { sent += m; return true }
    }

    private fun setup(): Triple<ExtensionRegistry, TelemetryClientExtension, FakeLink> {
        val ext = TelemetryClientExtension()
        val reg = ExtensionRegistry().apply { register(ext); start() }
        val link = FakeLink()
        reg.linkUp(link)
        reg.peerCaps(link, JSONArray().put("${Ext.TELEMETRY}/1"))
        return Triple(reg, ext, link)
    }

    private fun snap(seq: Int, bat: Int = 80, chg: Boolean = false, hlp: HelperHealthState = HelperHealthState.ALIVE) =
        TelemetryState(
            sims = listOf(SimTelemetry(0, 4, "MCI", "LTE", "in"), SimTelemetry(1, 2, "Irancell", "4G", "out")),
            bat = bat, chg = chg, hs = false, vpn = true, hlp = hlp, eco = false, ecoTh = 15,
        ).toJson(seq = seq, ts = 1_000L * seq)

    @Test fun requestsSnapshotOnLinkUpAndMergesSequentialDeltas() {
        val updates = mutableListOf<Pair<TelemetryState, Boolean>>()
        val (reg, ext, link) = setup()
        ext.onUpdate = { s, u -> updates += s to u }

        assertEquals(1, link.sent.size)
        assertEquals(Ext.TELEMETRY, link.sent[0].t)
        assertNotNull(link.sent[0].id)
        val reqId = link.sent[0].id

        assertTrue(reg.route(link, Message(Ext.TELEMETRY, snap(1, bat = 80), re = reqId)))
        assertEquals(1, ext.lastSeq)
        assertEquals(80, ext.latest?.bat)
        assertEquals(true, ext.latest?.sims?.get(0)?.hasService)
        assertEquals(false, ext.latest?.sims?.get(1)?.hasService)
        assertEquals(false, updates.last().second)

        val d2 = TelemetryDelta(seq = 2, ts = 2_000L, bat = 79, chg = true).toJson()
        assertTrue(reg.route(link, Message(Ext.TELEMETRY_DELTA, d2)))
        assertEquals(2, ext.lastSeq)
        assertEquals(79, ext.latest?.bat)
        assertEquals(true, ext.latest?.chg)
        assertEquals(true, ext.latest?.vpn)
        assertEquals(2, updates.size)
    }

    @Test fun dropsStaleDeltasAndStaleUnsolicitedSnapshots() {
        val (reg, ext, link) = setup()
        reg.route(link, Message(Ext.TELEMETRY, snap(5, bat = 60)))
        var count = 0
        ext.onUpdate = { _, _ -> count++ }

        reg.route(link, Message(Ext.TELEMETRY_DELTA, TelemetryDelta(seq = 5, ts = 5_000L, bat = 10).toJson()))
        reg.route(link, Message(Ext.TELEMETRY_DELTA, TelemetryDelta(seq = 4, ts = 4_000L, bat = 11).toJson()))
        reg.route(link, Message(Ext.TELEMETRY, snap(4, bat = 12)))
        assertEquals(0, count)
        assertEquals(60, ext.latest?.bat)

        // Reply (`re != null`) to refresh accepts a lower/reset seq.
        val rid = ext.refresh(reg.sessions(ext).single())!!
        reg.route(link, Message(Ext.TELEMETRY, snap(2, bat = 55), re = rid))
        assertEquals(1, count)
        assertEquals(55, ext.latest?.bat)
        assertEquals(2, ext.lastSeq)
    }

    @Test fun seqGapAndMissingBaselineRequestFullSnapshot() {
        val (reg, ext, link) = setup()
        val initialReq = link.sent.single().id
        // Reply with seq 1 clears requestedSnapshot.
        reg.route(link, Message(Ext.TELEMETRY, snap(1, bat = 90), re = initialReq))
        link.sent.clear()

        // Jump seq 1 -> 4 triggers exactly one recovery snapshot request.
        reg.route(link, Message(Ext.TELEMETRY_DELTA, TelemetryDelta(seq = 4, ts = 4_000L, bat = 14, eco = true, urg = true).toJson()))
        assertEquals(1, link.sent.size)
        assertEquals(Ext.TELEMETRY, link.sent[0].t)
        assertNotNull(link.sent[0].id)
        assertEquals(14, ext.latest?.bat)
        assertEquals(true, ext.latest?.eco)

        // Second gap while request is already in flight does not duplicate requests.
        reg.route(link, Message(Ext.TELEMETRY_DELTA, TelemetryDelta(seq = 7, ts = 7_000L, bat = 13).toJson()))
        assertEquals(1, link.sent.size)

        // Missing baseline after reset triggers recovery snapshot on delta.
        ext.reset()
        link.sent.clear()
        reg.route(link, Message(Ext.TELEMETRY_DELTA, TelemetryDelta(seq = 1, ts = 1_000L, bat = 50).toJson()))
        assertEquals(1, link.sent.size)
        assertEquals(50, ext.latest?.bat)
    }

    @Test fun ignoresMalformedAndErrorRepliesAndNormalizesService() {
        val (reg, ext, link) = setup()
        val reqId = link.sent.single().id
        reg.route(link, Message(T.ERROR, JSONObject().put("msg", "busy"), re = reqId))
        reg.route(link, Message(Ext.TELEMETRY, JSONObject().put("bad", true)))
        reg.route(link, Message(Ext.TELEMETRY_DELTA, JSONObject().put("seq", 0).put("ts", 1)))
        assertNull(ext.latest)

        val none = SimTelemetry.fromJson(JSONObject().put("sl", 0).put("sg", 3).put("cr", "MCI").put("sv", "none"))!!
        assertEquals("out", none.sv)
        assertFalse(none.hasService)
        assertFalse(SimTelemetry(0, 1, "MCI", sv = "emergency").hasService)
        assertFalse(SimTelemetry(0, 0, "MCI", sv = "off").hasService)
        assertTrue(SimTelemetry(0, 2, "MCI", sv = "in").hasService)
        assertTrue(SimTelemetry(0, 2, "MCI", sv = null).hasService)

        reg.linkDown(link)
        assertEquals(0, ext.lastSeq)
    }
}
