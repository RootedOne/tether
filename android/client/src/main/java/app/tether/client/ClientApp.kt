package app.tether.client

import android.app.Application
import android.content.Intent
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.telephony.PhoneNumberUtils
import android.telephony.TelephonyManager
import app.tether.audio.OpusCodec
import app.tether.client.calls.CallAudio
import app.tether.client.calls.CallTracker
import app.tether.client.calls.MicPolicy
import app.tether.client.calls.MicWarning
import app.tether.client.calls.TelecomBridge
import app.tether.client.link.BleCentral
import app.tether.client.link.Identity
import app.tether.client.link.LinkEvents
import app.tether.client.link.LinkJournal
import app.tether.client.link.LinkService
import app.tether.client.model.ClientCore
import app.tether.client.model.ClientHello
import app.tether.client.model.ClientState
import app.tether.client.model.Effects
import app.tether.client.model.LinkPort
import app.tether.client.model.Problem
import app.tether.client.model.SmsAnalysisCache
import app.tether.client.ui.CallActivity
import app.tether.client.ui.UssdActivity
import app.tether.client.model.UssdCodes
import app.tether.core.AudioFrame
import app.tether.core.CallEntry
import app.tether.core.LeftBehindPolicy
import app.tether.core.Message
import app.tether.core.PairingCode
import app.tether.core.Sms
import app.tether.core.SmsCategory
import app.tether.core.ext.ExtensionLink
import app.tether.core.ext.ExtensionRegistry
import app.tether.core.ext.LanClientExtension
import app.tether.core.ext.LanProtocol
import app.tether.core.ext.TelemetryClientExtension
import app.tether.client.ext.clientExtensions
import org.json.JSONObject
import java.io.File
import java.util.Locale
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/** Left-to-right isolate around a number (so "+98…" keeps its plus sign in a Persian layout), and its end. */
private const val LRI = 0x2066
private const val PDI = 0x2069

/** Wraps [s] in Unicode LRI/PDI isolates so numbers, USSD codes, OTPs, and percentages stay LTR in RTL layouts. */
internal fun ltr(s: String): String = StringBuilder(s.length + 2).appendCodePoint(LRI).append(s).appendCodePoint(PDI).toString()

/** Wires the link, the synced state, calls, call audio and notifications together. */
class ClientApp : Application(), LinkEvents {
    lateinit var identity: Identity; private set
    lateinit var journal: LinkJournal; private set
    lateinit var link: BleCentral; private set
    lateinit var state: ClientState; private set
    lateinit var calls: CallTracker; private set
    lateinit var extensions: ExtensionRegistry; private set
    lateinit var telemetry: TelemetryClientExtension; private set
    lateinit var lan: LanClientExtension; private set
    lateinit var analysisCache: SmsAnalysisCache; private set
    lateinit var leftBehind: LeftBehindPolicy; private set
    lateinit var audio: CallAudio; private set
    lateinit var telecom: TelecomBridge; private set
    lateinit var notifier: Notifier; private set
    /** The Messages chips: chats moved to a category by hand, and the user's folders (kept on this phone only). */
    val chatSort by lazy {
        val prefs = getSharedPreferences("chats", MODE_PRIVATE)
        app.tether.client.model.ChatSort(prefs.getString("sort", null)) { prefs.edit().putString("sort", it).apply() }
    }
    lateinit var core: ClientCore; private set
    val main = Handler(Looper.getMainLooper())
    private val io = Executors.newSingleThreadExecutor { r -> Thread(r, "store").apply { isDaemon = true } }
    private val listeners = CopyOnWriteArrayList<() -> Unit>()
    private val changePosted = AtomicBoolean(false)
    private val dataFile by lazy { File(filesDir, "tether-data.json") }
    private val leftBehindRunnable = Runnable {
        leftBehind.onAlertFired()
        notifier.showLeftBehind(identity.peerName ?: getString(R.string.android_phone))
    }
    @Volatile private var pendingSave: String? = null
    @Volatile var linkState = BleCentral.State.UNPAIRED; private set
    @Volatile var transport = "none"; private set
    var appVisible = false
        set(v) { field = v; state.appActive = v; if (v) link.appActive() }

    override fun onCreate() {
        super.onCreate()
        identity = Identity(this)
        journal = LinkJournal(filesDir)
        notifier = Notifier(this)
        analysisCache = SmsAnalysisCache(File(filesDir, "sms-analysis-cache.json"))
        leftBehind = LeftBehindPolicy(notifier.leftBehindEnabled, notifier.leftBehindGraceSeconds)
        link = BleCentral(this, identity, this)
        val port = object : LinkPort {
            override val isConnected get() = link.isConnected
            override fun send(t: String, b: JSONObject, expectReply: Boolean) = link.send(t, b, expectReply)
        }
        state = ClientState(port, effects)
        runCatching { if (dataFile.exists()) state.load(JSONObject(dataFile.readText())) }.onFailure { journal.add("saved data not readable: ${it.message}") }
        if (state.sms.isNotEmpty()) analysisCache.warm(state.sms) { changed() }
        audio = CallAudio(send = { link.sendAudio(it) }, log = { journal.add(it) }, hasMicPermission = { hasMicPermission() }, onMic = { changed() }, requireMicForeground = Build.VERSION.SDK_INT >= 30)
        telecom = TelecomBridge(this)
        calls = CallTracker(port, telecom, nameOf = { state.name(it) }, schedule = { ms, b -> main.postDelayed(b, ms) })
        val codecs = if (runCatching { OpusCodec.available() }.getOrDefault(false)) listOf("opus", "pcmu") else listOf("pcmu")
        // Extensions (protocol §7, docs/EXTENDING.md): register yours here. Handlers run on the main thread.
        telemetry = TelemetryClientExtension { snap, _ -> state.updateTelemetry(snap) }
        lan = LanClientExtension(
            onMessage = { m ->
                main.post {
                    if (link.isConnected && LanProtocol.isAllowedInboundType(m.t)) core.message(m)
                }
            },
            onStateChanged = { s, bytes ->
                main.post { state.updateLan(s, bytes) }
            },
        )
        extensions = ExtensionRegistry(log = { journal.add("ext: $it") }).apply {
            for (e in clientExtensions(telemetry, lan)) runCatching { register(e) }.onFailure { journal.add("ext: not registered: ${it.message}") }
            start()
        }
        val extLink = object : ExtensionLink {
            override val peerName get() = identity.peerName ?: "Android phone"
            override val peerKind = "phone"
            override val transport get() = this@ClientApp.transport
            override val inCall get() = calls.hasCalls
            override fun send(m: Message) = link.sendMessage(m)
        }
        core = ClientCore(state, calls, audio, ClientHello("android", deviceName(), codecs), extensions, extLink)
        telecom.register()
        notifier.channels()
        // JIT-compile the Opus encoder/decoder now: cold, the first seconds of a call cost several times more per frame.
        Thread({ runCatching { OpusCodec().apply { repeat(200) { i -> encode(ShortArray(320) { ((it * 37 + i) % 2000 - 1000).toShort() }).forEach { f -> decode(f) } } } } }, "opus-warmup")
            .apply { priority = Thread.MIN_PRIORITY }.start()
        if (identity.isPaired && hasLinkPermissions()) LinkService.start(this)
    }

    fun deviceName(): String = runCatching { Settings.Global.getString(contentResolver, "device_name") }.getOrNull()?.takeIf { it.isNotBlank() } ?: Build.MODEL

    fun hasLinkPermissions(): Boolean = linkPermissions().all { checkSelfPermission(it) == android.content.pm.PackageManager.PERMISSION_GRANTED }

    fun hasMicPermission(): Boolean = checkSelfPermission(android.Manifest.permission.RECORD_AUDIO) == android.content.pm.PackageManager.PERMISSION_GRANTED

    /** What is wrong with this phone's microphone for the call screen and the main screen (null: nothing). */
    val micWarning: MicWarning? get() = MicPolicy.warning(hasMicPermission(), audio.recorderFailed, audio.captureSilent)

    fun linkPermissions(): List<String> = if (Build.VERSION.SDK_INT >= 31)
        listOf(android.Manifest.permission.BLUETOOTH_SCAN, android.Manifest.permission.BLUETOOTH_CONNECT)
    else listOf(android.Manifest.permission.ACCESS_FINE_LOCATION)

    // ------------------------------------------------------------------ UI plumbing

    fun addListener(l: () -> Unit) = listeners.add(l)
    fun removeListener(l: () -> Unit) = listeners.remove(l)

    /** Coalesced: many changes in one burst redraw once. */
    fun changed() {
        if (changePosted.compareAndSet(false, true)) main.post {
            changePosted.set(false)
            // The Phone-app calling accounts follow the Android phone's SIMs (one per SIM).
            if (::telecom.isInitialized) runCatching { telecom.syncPhoneAccounts() }
            // A call on another device: in the notification bar with Move here.
            if (::calls.isInitialized) runCatching { notifier.syncRemoteCalls(calls.remote) }
            // The Android phone's battery below the alert level: a notification, again at every 5 % lower.
            runCatching { notifier.syncBattery() }
            if (::leftBehind.isInitialized && state.hostAirplane) applyLeftBehind(leftBehind.onSuppressedStateChanged(true))
            runCatching { notifier.syncLinkNotification() }
            listeners.forEach { runCatching { it() } }
        }
    }

    fun problem(kind: String, detail: String? = null) { state.problem = Problem(kind, detail); changed() }

    fun pair(code: PairingCode) {
        applyLeftBehind(LeftBehindPolicy.Action.Cancel)
        leftBehind.resetPairing()
        telemetry.reset()
        lan.close()
        analysisCache.clear()
        state.wipe()
        LinkService.start(this)
        link.pair(code)
    }

    fun unpair() {
        applyLeftBehind(LeftBehindPolicy.Action.Cancel)
        leftBehind.resetPairing()
        telemetry.reset()
        lan.close()
        analysisCache.clear()
        link.unpair()
        state.wipe()
        notifier.clearAll()
    }

    fun setLeftBehindEnabled(on: Boolean) {
        notifier.leftBehindEnabled = on
        leftBehind.enabled = on
        if (!on) applyLeftBehind(leftBehind.onSuppressedStateChanged(true))
        changed()
    }

    fun setLeftBehindGraceSeconds(seconds: Int) {
        val clamped = seconds.coerceAtLeast(LeftBehindPolicy.MIN_GRACE_SECONDS)
        notifier.leftBehindGraceSeconds = clamped
        leftBehind.graceSeconds = clamped
        changed()
    }

    private fun applyLeftBehind(action: LeftBehindPolicy.Action) {
        when (action) {
            LeftBehindPolicy.Action.Cancel -> {
                main.removeCallbacks(leftBehindRunnable)
                notifier.cancelLeftBehind()
            }
            is LeftBehindPolicy.Action.Schedule -> {
                main.removeCallbacks(leftBehindRunnable)
                main.postDelayed(leftBehindRunnable, action.afterSeconds * 1_000L)
            }
            LeftBehindPolicy.Action.None -> Unit
        }
    }

    /** The call screen: the Phone app's for a call in the Phone app (if Android lets this app open it), else this app's. */
    fun openCallScreen() {
        if (telecom.inPhoneApp(calls.calls.firstOrNull()?.local) && telecom.showPhoneAppCallScreen()) return
        runCatching { startActivity(Intent(this, CallActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
    }

    /** Keeps the link service in the foreground; during a call also as a phone-call / microphone service. */
    fun service(callMode: Boolean) = LinkService.callMode(this, callMode, visibleRequest = appVisible)

    /** The carrier-code screen with [code], sent at once (a code dialed in the Phone app or a tel: link). */
    fun openUssd(code: String, sub: Int?) {
        runCatching {
            startActivity(Intent(this, UssdActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                .putExtra(UssdActivity.EXTRA_CODE, code).putExtra(UssdActivity.EXTRA_SEND, true)
                .apply { sub?.let { putExtra(UssdActivity.EXTRA_SUB, it) } })
        }
    }

    /** Dials from this phone through Telecom (onCreateOutgoingConnection asks the Android phone). */
    fun dial(number: String, sub: Int?) {
        // A carrier code (*123#): runs as USSD, not as a call.
        if (UssdCodes.valid(number)) { openUssd(number, sub); return }
        val n = app.tether.client.model.dialable(number)
        if (n.isEmpty()) return
        if (!link.isConnected) { problem(Problem.NOT_CONNECTED); return }
        service(callMode = true)
        if (!telecom.placeCall(n, sub)) problem(Problem.CALL_FAILED)
    }

    private val countryIso: String by lazy {
        val tm = getSystemService(TelephonyManager::class.java)
        (tm?.simCountryIso?.takeIf { it.isNotEmpty() } ?: tm?.networkCountryIso?.takeIf { it.isNotEmpty() } ?: Locale.getDefault().country).uppercase()
    }

    /** A number as people read it (PhoneNumberUtils with this phone's country), left-to-right even in Persian. */
    fun format(number: String): String {
        if (number.isEmpty()) return getString(R.string.unknown)
        val f = runCatching { PhoneNumberUtils.formatNumber(number, countryIso) }.getOrNull() ?: number
        return ltr(f)
    }

    fun displayName(number: String) = state.name(number) ?: format(number)

    // ------------------------------------------------------------------ effects of the synced state

    private val effects = object : Effects {
        override fun showSms(m: Sms, from: String?, sim: String?) {
            if (notifier.autoMuteAds && analysisCache.analyzeNow(m).category == SmsCategory.ADS) return
            notifier.showSms(m, from ?: format(m.addr), sim)
        }
        override fun clearSms(thread: Long) = notifier.clearSms(thread)
        override fun clearSmsIds(ids: List<Long>) = notifier.clearSmsIds(ids)
        override fun showMissedCall(c: CallEntry, from: String?, sim: String?) {
            // A call that rang in the Phone app is already there as a missed call.
            if (::telecom.isInitialized && telecom.missedInPhoneApp(c.num)) return
            notifier.showMissedCall(c, from ?: format(c.num), sim)
        }
        override fun schedule(ms: Long, block: () -> Unit) { main.postDelayed(block, ms) }
        override fun changed() = this@ClientApp.changed()
        override fun save(json: String) {
            // Debounced: a sync of thousands of texts writes once.
            val first = pendingSave == null
            pendingSave = json
            if (first) io.execute {
                Thread.sleep(1000)
                val s = pendingSave ?: return@execute
                pendingSave = null
                runCatching { val tmp = File(dataFile.path + ".tmp"); tmp.writeText(s); tmp.renameTo(dataFile) }
            }
        }
    }

    // ------------------------------------------------------------------ link events (link thread → main)

    override fun onState(s: BleCentral.State) {
        linkState = s
        if (s == BleCentral.State.OFF && ::leftBehind.isInitialized) {
            main.post { applyLeftBehind(leftBehind.onSuppressedStateChanged(true)) }
        }
        changed()
    }
    override fun onUp(transport: String) {
        this.transport = transport
        main.post {
            applyLeftBehind(leftBehind.onConnected())
            core.linkUp()
            changed()
        }
    }
    override fun onDown(reason: String) {
        transport = "none"
        main.post {
            val mapped = when {
                reason == "bluetooth off" -> LeftBehindPolicy.DisconnectReason.BLUETOOTH_POWERED_OFF
                reason == "unpaired" -> LeftBehindPolicy.DisconnectReason.UNPAIRED
                reason == "pairing" -> LeftBehindPolicy.DisconnectReason.MANUAL_DISCONNECT
                state.hostAirplane -> LeftBehindPolicy.DisconnectReason.AIRPLANE_MODE
                else -> LeftBehindPolicy.DisconnectReason.UNEXPECTED
            }
            telemetry.reset()
            lan.close()
            core.linkDown()
            applyLeftBehind(leftBehind.onDisconnected(mapped, System.currentTimeMillis()))
            changed()
        }
    }
    override fun onMessage(m: Message) { main.post { core.message(m) } }
    override fun onAudio(f: AudioFrame) = core.audio(f)
    override fun onProblem(kind: String) { main.post { problem(kind) } }
    override fun log(line: String) = journal.add(line)
}
