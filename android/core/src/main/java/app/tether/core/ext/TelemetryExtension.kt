package app.tether.core.ext

import app.tether.core.Ext
import app.tether.core.Message
import app.tether.core.T
import org.json.JSONArray
import org.json.JSONObject
import java.util.concurrent.ConcurrentHashMap

/** Health state of Android's uid 2000 shell helper reported in `x.tether.telemetry` (§7.10). */
enum class HelperHealthState(val wire: String) {
    ALIVE("alive"),
    DEAD_AFTER_REBOOT("dead_after_reboot"),
    UNPAIRED("unpaired"),
    STOPPED("stopped");

    companion object {
        fun fromWire(value: String?): HelperHealthState? = entries.firstOrNull { it.wire == value }
    }
}

/** Radio state for one SIM slot reported inside telemetry. */
data class SimTelemetry(
    val sl: Int,
    val sg: Int,
    val cr: String,
    val nt: String? = null,
    val sv: String? = null,
) {
    /** True when the SIM has normal service (or older frames omit [sv]). */
    val hasService: Boolean get() = sv == null || sv == "in"

    fun toJson(): JSONObject = JSONObject().apply {
        put("sl", sl)
        put("sg", sg.coerceIn(-1, 4))
        put("cr", cr)
        nt?.takeIf { it.isNotEmpty() }?.let { put("nt", it) }
        sv?.takeIf { it.isNotEmpty() }?.let { put("sv", it) }
    }

    companion object {
        fun fromJson(o: JSONObject): SimTelemetry? {
            if (!o.has("sl") || !o.has("sg")) return null
            val sl = o.optInt("sl", -1)
            val sg = o.optInt("sg", -99)
            if (sl !in 0..3 || sg < -1 || sg > 10) return null
            val cr = o.opt("cr") as? String ?: return null
            val nt = (o.opt("nt") as? String)?.takeIf { it.isNotEmpty() }
            val sv = when (val raw = (o.opt("sv") as? String)?.takeIf { it.isNotEmpty() }) {
                "none", "out" -> "out"
                in VALID_SERVICE -> raw
                else -> null
            }
            return SimTelemetry(sl = sl, sg = sg.coerceIn(-1, 4), cr = cr, nt = nt, sv = sv)
        }

        private val VALID_SERVICE = setOf("in", "out", "emergency", "off")
    }
}

/** Full telemetry snapshot (`x.tether.telemetry`). */
data class TelemetryState(
    val sims: List<SimTelemetry>? = null,
    val bat: Int? = null,
    val chg: Boolean? = null,
    val hs: Boolean? = null,
    val vpn: Boolean? = null,
    val hlp: HelperHealthState? = null,
    val eco: Boolean? = null,
    val ecoTh: Int? = null,
) {
    fun isUrgentTransitionFrom(previous: TelemetryState?): Boolean {
        if (previous == null) return hlp == HelperHealthState.DEAD_AFTER_REBOOT || hlp == HelperHealthState.UNPAIRED || eco == true
        if (hlp != previous.hlp && (hlp == HelperHealthState.DEAD_AFTER_REBOOT || hlp == HelperHealthState.UNPAIRED)) return true
        if (eco == true && previous.eco != true) return true
        val th = ecoTh ?: previous.ecoTh
        if (th != null && bat != null && chg != true && bat <= th && (previous.bat == null || previous.bat > th || previous.chg == true)) {
            return true
        }
        return false
    }

    fun diff(previous: TelemetryState?, seq: Int, ts: Long, urgent: Boolean = false): TelemetryDelta? {
        if (previous == null) {
            return TelemetryDelta(
                seq = seq, ts = ts, sims = sims, bat = bat, chg = chg, hs = hs,
                vpn = vpn, hlp = hlp, eco = eco, ecoTh = ecoTh, urg = if (urgent) true else null,
            )
        }
        val dSims = if (sims != previous.sims) sims else null
        val dBat = if (bat != previous.bat) bat else null
        val dChg = if (chg != previous.chg) chg else null
        val dHs = if (hs != previous.hs) hs else null
        val dVpn = if (vpn != previous.vpn) vpn else null
        val dHlp = if (hlp != previous.hlp) hlp else null
        val dEco = if (eco != previous.eco) eco else null
        val dEcoTh = if (ecoTh != previous.ecoTh) ecoTh else null
        if (dSims == null && dBat == null && dChg == null && dHs == null &&
            dVpn == null && dHlp == null && dEco == null && dEcoTh == null
        ) return null
        return TelemetryDelta(
            seq = seq, ts = ts, sims = dSims, bat = dBat, chg = dChg, hs = dHs,
            vpn = dVpn, hlp = dHlp, eco = dEco, ecoTh = dEcoTh, urg = if (urgent) true else null,
        )
    }

    fun apply(delta: TelemetryDelta): TelemetryState = TelemetryState(
        sims = delta.sims ?: sims,
        bat = delta.bat ?: bat,
        chg = delta.chg ?: chg,
        hs = delta.hs ?: hs,
        vpn = delta.vpn ?: vpn,
        hlp = delta.hlp ?: hlp,
        eco = delta.eco ?: eco,
        ecoTh = delta.ecoTh ?: ecoTh,
    )

    fun toJson(seq: Int, ts: Long, urgent: Boolean = false): JSONObject =
        TelemetryDelta(seq = seq, ts = ts, sims = sims, bat = bat, chg = chg, hs = hs, vpn = vpn,
            hlp = hlp, eco = eco, ecoTh = ecoTh, urg = if (urgent) true else null).toJson()

    companion object {
        fun fromJson(o: JSONObject): TelemetryState {
            val delta = TelemetryDelta.fromJson(o)
            return TelemetryState(
                sims = delta?.sims,
                bat = delta?.bat,
                chg = delta?.chg,
                hs = delta?.hs,
                vpn = delta?.vpn,
                hlp = delta?.hlp,
                eco = delta?.eco,
                ecoTh = delta?.ecoTh,
            )
        }
    }
}

/** Sparse delta or full wire frame for `x.tether.telemetry` / `x.tether.telemetry.delta`. */
data class TelemetryDelta(
    val seq: Int,
    val ts: Long,
    val sims: List<SimTelemetry>? = null,
    val bat: Int? = null,
    val chg: Boolean? = null,
    val hs: Boolean? = null,
    val vpn: Boolean? = null,
    val hlp: HelperHealthState? = null,
    val eco: Boolean? = null,
    val ecoTh: Int? = null,
    val urg: Boolean? = null,
) {
    fun toJson(): JSONObject = JSONObject().apply {
        put("seq", seq)
        put("ts", ts)
        sims?.let { list -> put("sims", JSONArray().apply { list.forEach { put(it.toJson()) } }) }
        bat?.let { put("bat", it.coerceIn(0, 100)) }
        chg?.let { put("chg", it) }
        hs?.let { put("hs", it) }
        vpn?.let { put("vpn", it) }
        hlp?.let { put("hlp", it.wire) }
        eco?.let { put("eco", it) }
        ecoTh?.let { put("ecoTh", it.coerceIn(5, 50)) }
        if (urg == true) put("urg", true)
    }

    fun canonicalBytes(): ByteArray = TelemetryCodec.canonicalJson(toJson())

    fun toState(): TelemetryState = TelemetryState(
        sims = sims, bat = bat, chg = chg, hs = hs, vpn = vpn, hlp = hlp, eco = eco, ecoTh = ecoTh,
    )

    companion object {
        fun fromJson(o: JSONObject): TelemetryDelta? {
            val seqAny = o.opt("seq") as? Number ?: return null
            val tsAny = o.opt("ts") as? Number ?: return null
            val seq = seqAny.toInt()
            if (seq < 1) return null
            val simsArr = o.optJSONArray("sims")
            val sims = simsArr?.let { arr ->
                ArrayList<SimTelemetry>(minOf(arr.length(), 4)).apply {
                    for (i in 0 until minOf(arr.length(), 4)) {
                        val item = arr.optJSONObject(i) ?: continue
                        SimTelemetry.fromJson(item)?.let(::add)
                    }
                }
            }
            val bat = (o.opt("bat") as? Number)?.toInt()?.coerceIn(0, 100)
            val chg = o.opt("chg") as? Boolean
            val hs = o.opt("hs") as? Boolean
            val vpn = o.opt("vpn") as? Boolean
            val hlp = HelperHealthState.fromWire(o.opt("hlp") as? String)
            val eco = o.opt("eco") as? Boolean
            val ecoTh = (o.opt("ecoTh") as? Number)?.toInt()?.coerceIn(5, 50)
            val urg = (o.opt("urg") as? Boolean)?.takeIf { it }
            return TelemetryDelta(
                seq = seq, ts = tsAny.toLong(), sims = sims, bat = bat, chg = chg, hs = hs,
                vpn = vpn, hlp = hlp, eco = eco, ecoTh = ecoTh, urg = urg,
            )
        }
    }
}

/** Canonical sorted-key JSON serializer matching Swift `JSONEncoder([.sortedKeys, .withoutEscapingSlashes])`. */
object TelemetryCodec {
    fun canonicalJson(obj: JSONObject): ByteArray = buildString { appendJson(obj, this) }.toByteArray(Charsets.UTF_8)

    fun canonicalEnvelope(t: String, b: JSONObject, id: Int? = null, re: Int? = null): ByteArray {
        val env = JSONObject().put("t", t).put("b", b)
        id?.let { env.put("id", it) }
        re?.let { env.put("re", it) }
        return canonicalJson(env)
    }

    private fun appendJson(v: Any?, out: StringBuilder) {
        when (v) {
            null, JSONObject.NULL -> out.append("null")
            is JSONObject -> {
                out.append('{')
                val keys = v.keys().asSequence().toList().sorted()
                var first = true
                for (k in keys) {
                    val value = v.opt(k) ?: continue
                    if (value === JSONObject.NULL) continue
                    if (!first) out.append(',')
                    first = false
                    appendString(k, out)
                    out.append(':')
                    appendJson(value, out)
                }
                out.append('}')
            }
            is JSONArray -> {
                out.append('[')
                for (i in 0 until v.length()) {
                    if (i > 0) out.append(',')
                    appendJson(v.opt(i), out)
                }
                out.append(']')
            }
            is String -> appendString(v, out)
            is Boolean -> out.append(if (v) "true" else "false")
            is Int, is Long -> out.append(v.toString())
            is Number -> {
                val d = v.toDouble()
                if (d.isFinite()) {
                    val asLong = d.toLong()
                    if (d == asLong.toDouble()) out.append(asLong) else out.append(v.toString())
                } else {
                    out.append("null")
                }
            }
            else -> appendString(v.toString(), out)
        }
    }

    private fun appendString(s: String, out: StringBuilder) {
        out.append('"')
        for (ch in s) {
            when (ch) {
                '"' -> out.append("\\\"")
                '\\' -> out.append("\\\\")
                '\b' -> out.append("\\b")
                '\u000C' -> out.append("\\f")
                '\n' -> out.append("\\n")
                '\r' -> out.append("\\r")
                '\t' -> out.append("\\t")
                else -> if (ch.code < 0x20) out.append(String.format("\\u%04x", ch.code)) else out.append(ch)
            }
        }
        out.append('"')
    }
}

/** Pure debounce + delta state machine for one peer link. */
class TelemetryThrottle(
    private val minIntervalMs: Long = 5_000L,
    private val clock: () -> Long = System::currentTimeMillis,
) {
    sealed class Decision {
        data object Skip : Decision()
        data object Defer : Decision()
        data class Send(val type: String, val delta: TelemetryDelta, val snapshot: TelemetryState) : Decision()
    }

    private var lastSent: TelemetryState? = null
    private var lastSentAtMs: Long = Long.MIN_VALUE
    private var seq: Int = 0
    private var pendingDirty: Boolean = false
    private var pendingUrgent: Boolean = false

    fun reset() {
        lastSent = null
        lastSentAtMs = Long.MIN_VALUE
        seq = 0
        pendingDirty = false
        pendingUrgent = false
    }

    /** Marks a full snapshot already delivered (e.g. reply to a client request). */
    fun recordFullSent(snapshot: TelemetryState, urgent: Boolean = false): TelemetryDelta {
        val now = clock()
        seq += 1
        lastSent = snapshot
        lastSentAtMs = now
        pendingDirty = false
        pendingUrgent = false
        return snapshot.diff(previous = null, seq = seq, ts = now, urgent = urgent)!!
    }

    /** Evaluates whether [current] should emit a full frame, delta, defer, or skip right now. */
    fun evaluate(
        current: TelemetryState,
        urgent: Boolean = false,
        deferNonUrgent: Boolean = false,
    ): Decision {
        val now = clock()
        val prev = lastSent
        val effectiveUrgent = urgent || current.isUrgentTransitionFrom(prev)
        val candidate = current.diff(previous = prev, seq = seq + 1, ts = now, urgent = effectiveUrgent)
            ?: run {
                pendingDirty = false
                pendingUrgent = false
                return Decision.Skip
            }
        if (deferNonUrgent && !effectiveUrgent) {
            pendingDirty = true
            return Decision.Defer
        }
        val elapsed = if (lastSentAtMs == Long.MIN_VALUE) Long.MAX_VALUE else now - lastSentAtMs
        if (prev != null && !effectiveUrgent && elapsed < minIntervalMs) {
            pendingDirty = true
            return Decision.Defer
        }
        seq += 1
        val type = if (prev == null) Ext.TELEMETRY else Ext.TELEMETRY_DELTA
        lastSent = current
        lastSentAtMs = now
        pendingDirty = false
        pendingUrgent = false
        return Decision.Send(type = type, delta = candidate, snapshot = current)
    }

    fun hasPending(): Boolean = pendingDirty
    fun hasPendingUrgent(): Boolean = pendingUrgent
}

/**
 * Built-in delta telemetry extension (`x.tether.telemetry`, §7.10).
 * Host-side (Android phone) implementation pushes a full snapshot when a peer negotiates `x.tether.telemetry/1`,
 * answers `x.tether.telemetry` requests, and emits debounced `x.tether.telemetry.delta` frames on change.
 */
class TelemetryExtension(
    private val snapshotProvider: () -> TelemetryState? = { null },
    private val clock: () -> Long = System::currentTimeMillis,
    private val minIntervalMs: Long = 5_000L,
) : TetherExtension {
    override val id = Ext.TELEMETRY
    override val types = setOf(Ext.TELEMETRY, Ext.TELEMETRY_DELTA)

    @Volatile private var host: ExtensionHost? = null
    private val perLink = ConcurrentHashMap<ExtensionLink, TelemetryThrottle>()

    override fun start(host: ExtensionHost) {
        this.host = host
    }

    override fun stop() {
        host = null
        perLink.clear()
    }

    override fun onLink(session: ExtensionSession, up: Boolean) {
        val throttle = perLink.getOrPut(session.link) { TelemetryThrottle(minIntervalMs, clock) }
        throttle.reset()
        if (!up) {
            perLink.remove(session.link)
            return
        }
        if (session.dry) return
        val current = snapshotProvider() ?: return
        val delta = synchronized(throttle) { throttle.recordFullSent(current, urgent = current.isUrgentTransitionFrom(null)) }
        session.send(Ext.TELEMETRY, delta.toJson())
    }

    override fun onMessage(session: ExtensionSession, message: Message) {
        if (message.re != null) return
        if (message.t != Ext.TELEMETRY || message.id == null) return
        val current = snapshotProvider() ?: TelemetryState()
        val throttle = perLink.getOrPut(session.link) { TelemetryThrottle(minIntervalMs, clock) }
        val delta = synchronized(throttle) { throttle.recordFullSent(current, urgent = false) }
        session.reply(message, delta.toJson(), t = Ext.TELEMETRY)
    }

    override fun status(): JSONObject? {
        val s = snapshotProvider() ?: return null
        if (s.hlp == null && s.eco == null) return null
        return JSONObject().apply {
            s.hlp?.let { put("hlp", it.wire) }
            s.eco?.let { put("eco", it) }
        }
    }

    /** Notifies connected agreed peers that telemetry changed; debounces normal changes to >= 5 s. */
    fun notifyChanged(urgent: Boolean = false) {
        val h = host ?: return
        val current = snapshotProvider() ?: return
        for (session in h.sessions()) {
            pushToSession(session, current, urgent)
        }
    }

    /** Flushes any deferred changes (e.g. after debounce elapsed or GATT call finished). */
    fun flushPending() {
        val h = host ?: return
        val current = snapshotProvider() ?: return
        for (session in h.sessions()) {
            val throttle = perLink[session.link] ?: continue
            val dirty = synchronized(throttle) { throttle.hasPending() }
            if (dirty) pushToSession(session, current, urgent = false)
        }
    }

    private fun pushToSession(session: ExtensionSession, current: TelemetryState, urgent: Boolean) {
        val throttle = perLink.getOrPut(session.link) { TelemetryThrottle(minIntervalMs, clock) }
        val deferForGattCall = session.link.inCall && session.transport == "gatt"
        val decision = synchronized(throttle) {
            throttle.evaluate(current, urgent = urgent, deferNonUrgent = deferForGattCall)
        }
        if (decision is TelemetryThrottle.Decision.Send) {
            session.send(decision.type, decision.delta.toJson())
        }
    }
}

/**
 * Client-side handler for `x.tether.telemetry` (§7.10), mirroring Swift `TelemetryExtension`.
 * Merges incoming snapshots and sparse deltas, drops stale frames, and requests recovery snapshots on `seq` gaps
 * or when a delta arrives without a baseline snapshot.
 */
class TelemetryClientExtension(
    var onUpdate: ((TelemetryState, Boolean) -> Unit)? = null,
) : TetherExtension {
    override val id = Ext.TELEMETRY
    override val types = setOf(Ext.TELEMETRY, Ext.TELEMETRY_DELTA)

    var latest: TelemetryState? = null; private set
    var lastSeq: Int = 0; private set

    private var host: ExtensionHost? = null
    private var requestedSnapshot = false

    override fun start(host: ExtensionHost) {
        this.host = host
    }

    override fun stop() {
        host = null
    }

    override fun onLink(session: ExtensionSession, up: Boolean) {
        lastSeq = 0
        requestedSnapshot = false
        if (up && latest == null) {
            requestedSnapshot = session.request(Ext.TELEMETRY, JSONObject()) != null
        }
    }

    fun refresh(session: ExtensionSession): Int? {
        requestedSnapshot = true
        return session.request(Ext.TELEMETRY, JSONObject())
    }

    fun reset() {
        latest = null
        lastSeq = 0
        requestedSnapshot = false
    }

    override fun onMessage(session: ExtensionSession, message: Message) {
        if (message.re != null && message.t == T.ERROR) {
            host?.log("telemetry error reply ignored")
            return
        }
        val delta = TelemetryDelta.fromJson(message.b) ?: run {
            host?.log("telemetry payload ignored: malformed ${message.t}")
            return
        }
        val isFull = message.t == Ext.TELEMETRY
        if (!isFull && delta.seq <= lastSeq) return
        if (isFull && delta.seq < lastSeq && message.re == null) return

        val urgent = delta.urg == true
        val current = latest
        val nextState = when {
            isFull -> {
                requestedSnapshot = false
                delta.toState()
            }
            current != null && delta.seq == lastSeq + 1 -> current.apply(delta)
            else -> {
                if (!requestedSnapshot) {
                    requestedSnapshot = session.request(Ext.TELEMETRY, JSONObject()) != null
                }
                (current ?: TelemetryState()).apply(delta)
            }
        }
        lastSeq = delta.seq
        latest = nextState
        onUpdate?.invoke(nextState, urgent)
    }
}
