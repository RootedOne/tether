package app.tether.data

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.util.Log
import app.tether.TetherApp
import app.tether.adb.Adb
import org.json.JSONArray
import org.json.JSONObject

/**
 * A text a client scheduled (`sms.schedule`): this phone keeps it and sends it at [at] (ms since the epoch), with or
 * without a client connected. [err]: sending it failed (it stays, so the client can say so and send it again).
 */
data class Scheduled(val id: String, val to: String, val body: String, val at: Long, val sub: Int?, val err: String? = null) {
    fun json(): JSONObject = JSONObject().put("id", id).put("to", to).put("body", body).put("at", at)
        .apply { sub?.let { put("sub", it) }; err?.let { put("err", it) } }

    companion object {
        /** The longest text, and the furthest time, a client may schedule (refused beyond them). */
        const val MAX_BODY = 5000
        const val MAX_AHEAD_MS = 400L * 24 * 3600 * 1000
        const val MAX_PENDING = 50
        /** A text not sent within this long after its time (the phone was off) is not sent late: it fails with [MISSED]. */
        const val LATE_MS = 60 * 60_000L
        const val MISSED = "missed: the Android phone was off or asleep at its time"

        fun of(o: JSONObject) = Scheduled(o.optString("id"), o.optString("to"), o.optString("body"), o.optLong("at"),
            if (o.has("sub")) o.getInt("sub") else null, o.optString("err").takeIf { it.isNotEmpty() })

        /** Why a `sms.schedule` body is refused, or null. */
        fun invalid(b: JSONObject, now: Long, pendingCount: Int = 0, isReplacement: Boolean = false): String? = when {
            b.optString("id").let { it.isEmpty() || it.length > 64 } -> "bad id"
            b.optString("to").isBlank() -> "empty recipient"
            b.optString("body").isEmpty() -> "empty text"
            b.optString("body").length > MAX_BODY -> "text too long"
            b.optLong("at") <= 0 || b.optLong("at") > now + MAX_AHEAD_MS -> "bad time"
            !isReplacement && pendingCount >= MAX_PENDING -> "too many scheduled texts"
            else -> null
        }
    }
}

/** The pure part: which texts are due, and when the next one is (tested). */
object ScheduleRules {
    /** Due now: not failed, time reached, not missed (a time already past when it was set is kept as "now"). */
    fun due(items: List<Scheduled>, now: Long): List<Scheduled> =
        items.filter { it.err == null && it.at <= now && now - it.at <= Scheduled.LATE_MS }.sortedBy { it.at }

    /** Not sent within [Scheduled.LATE_MS] of its time (the phone was off): these are not sent late. */
    fun missed(items: List<Scheduled>, now: Long): List<Scheduled> = items.filter { it.err == null && now - it.at > Scheduled.LATE_MS }

    /** The earliest time still to come among texts not failed, or null. */
    fun next(items: List<Scheduled>): Long? = items.filter { it.err == null }.minOfOrNull { it.at }

    /** [items] with [s] put in (an item with the same id is replaced). */
    fun put(items: List<Scheduled>, s: Scheduled): List<Scheduled> = (items.filterNot { it.id == s.id } + s).sortedBy { it.at }
}

enum class ArmMode {
    NONE,
    EXACT,
    INEXACT_FALLBACK,
}

/** Pure exact-alarm decision and permission-prompt policy for Android 12+ Doze handling. */
object ExactAlarmPolicy {
    fun needsPermissionPrompt(sdkInt: Int, canScheduleExact: Boolean): Boolean =
        sdkInt >= Build.VERSION_CODES.S && !canScheduleExact

    fun chooseMode(sdkInt: Int, canScheduleExact: Boolean, hasNext: Boolean): ArmMode = when {
        !hasNext -> ArmMode.NONE
        sdkInt < Build.VERSION_CODES.S || canScheduleExact -> ArmMode.EXACT
        else -> ArmMode.INEXACT_FALLBACK
    }

    fun settingsIntent(packageName: String, sdkInt: Int = Build.VERSION.SDK_INT): Intent {
        val action = if (sdkInt >= Build.VERSION_CODES.S) {
            Settings.ACTION_REQUEST_SCHEDULE_EXACT_ALARM
        } else {
            Settings.ACTION_APPLICATION_DETAILS_SETTINGS
        }
        return Intent(action, Uri.parse("package:$packageName")).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
    }
}

/**
 * The scheduled texts, kept in SharedPreferences, and the alarm that sends them. An exact alarm when Android allows
 * it (Android 12+: "Alarms & reminders", which Tether's adb grants), else one that may come a few minutes late in
 * Doze. Re-armed on every change, on boot and on app update (the app starting).
 */
class ScheduledSms(private val app: TetherApp) {
    private val prefs = app.getSharedPreferences("scheduled_sms", Context.MODE_PRIVATE)

    @Synchronized fun list(): List<Scheduled> = runCatching {
        val a = JSONArray(prefs.getString("items", "[]"))
        (0 until a.length()).map { Scheduled.of(a.getJSONObject(it)) }
    }.getOrDefault(emptyList())

    @Synchronized private fun save(items: List<Scheduled>) {
        prefs.edit().putString("items", JSONArray(items.map { it.json() }).toString()).commit()
        arm(items)
    }

    @Synchronized fun put(s: Scheduled) {
        // Already paired phones got no exact-alarm grant at setup: asked for through adb when needed (at most every 6 h).
        if (Build.VERSION.SDK_INT >= 31 && app.getSystemService(AlarmManager::class.java)?.canScheduleExactAlarms() == false &&
            app.prefs.getBoolean("adb_paired", false) && System.currentTimeMillis() - prefs.getLong("exact_asked", 0) > 6 * 3600_000L) {
            prefs.edit().putLong("exact_asked", System.currentTimeMillis()).apply()
            Log.i("Tether", "scheduled sms: exact alarms ${runCatching { Adb.allowExactAlarms(app) }.getOrNull()?.trim()}")
        }
        save(ScheduleRules.put(list(), s))
    }
    @Synchronized fun remove(id: String) = save(list().filterNot { it.id == id })
    @Synchronized fun fail(s: Scheduled, err: String) = save(ScheduleRules.put(list(), s.copy(err = err)))

    /** The body of `sms.scheduled`: every scheduled text, earliest first. */
    fun json(): JSONObject = JSONObject().put("items", JSONArray(list().map { it.json() }))

    fun canScheduleExactAlarms(): Boolean {
        val am = app.getSystemService(AlarmManager::class.java) ?: return Build.VERSION.SDK_INT < Build.VERSION_CODES.S
        return Build.VERSION.SDK_INT < Build.VERSION_CODES.S || am.canScheduleExactAlarms()
    }

    fun needsExactAlarmPermission(): Boolean =
        ExactAlarmPolicy.needsPermissionPrompt(Build.VERSION.SDK_INT, canScheduleExactAlarms())

    @Synchronized fun arm(items: List<Scheduled> = list()): ArmMode {
        val am = app.getSystemService(AlarmManager::class.java) ?: return ArmMode.NONE
        val pi = PendingIntent.getBroadcast(app, 0, Intent(app, ScheduledSmsReceiver::class.java),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val at = ScheduleRules.next(items)
        val canExact = Build.VERSION.SDK_INT < Build.VERSION_CODES.S || am.canScheduleExactAlarms()
        var mode = ExactAlarmPolicy.chooseMode(Build.VERSION.SDK_INT, canExact, hasNext = at != null)
        if (at == null || mode == ArmMode.NONE) {
            am.cancel(pi)
            return ArmMode.NONE
        }
        try {
            if (mode == ArmMode.EXACT) am.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, pi)
            else am.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, pi)
        } catch (_: SecurityException) {
            mode = ArmMode.INEXACT_FALLBACK
            am.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, pi)
        }
        Log.i("Tether", "scheduled sms: next at $at ($mode), ${items.size} kept")
        return mode
    }
}

/** Re-arms pending scheduled SMS immediately when the user grants "Alarms & reminders" in Settings. */
class ExactAlarmPermissionReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != AlarmManager.ACTION_SCHEDULE_EXACT_ALARM_PERMISSION_STATE_CHANGED) return
        val app = context.applicationContext as? TetherApp ?: return
        runCatching { app.scheduled.arm() }
        runCatching { app.hub.triggerDueScheduled() }
    }
}

/** The scheduled-text alarm: sends what is due (Hub.sendDueScheduled) and arms the next one. */
class ScheduledSmsReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val app = context.applicationContext as TetherApp
        val done = goAsync()
        val pm = context.getSystemService(android.os.PowerManager::class.java)
        val wl = runCatching {
            pm?.newWakeLock(android.os.PowerManager.PARTIAL_WAKE_LOCK, "tether:scheduled_sms")?.apply {
                setReferenceCounted(false)
                acquire(15_000L)
            }
        }.getOrNull()
        Thread({
            try {
                app.hub.sendDueScheduled()
            } catch (t: Throwable) {
                Log.w("Tether", "scheduled sms", t)
            } finally {
                runCatching { if (wl?.isHeld == true) wl.release() }
                done.finish()
            }
        }, "scheduled-sms-send").start()
    }
}
