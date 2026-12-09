package app.tether.adb

import android.content.Context
import android.provider.Settings
import app.tether.TetherApp
import app.tether.core.ext.HelperHealthState

/**
 * Classifies and tracks Android's uid 2000 shell helper health across reboots.
 * Pure classification helpers ([classify], [detectReboot]) run on JVM without Android framework state.
 */
object HelperHealth {
    const val PREF_DEAD_AFTER_REBOOT = "helper_dead_after_reboot"
    const val PREF_LAST_BOOT_COUNT = "last_boot_count"

    fun classify(
        helperConnected: Boolean,
        deadAfterReboot: Boolean,
        adbPaired: Boolean,
        tcpArmed: Boolean,
    ): HelperHealthState = when {
        helperConnected -> HelperHealthState.ALIVE
        deadAfterReboot && (adbPaired || tcpArmed) -> HelperHealthState.DEAD_AFTER_REBOOT
        !adbPaired && !tcpArmed -> HelperHealthState.UNPAIRED
        else -> HelperHealthState.STOPPED
    }

    fun detectReboot(lastBootCount: Int, currentBootCount: Int, hadHelperArmed: Boolean): Boolean =
        hadHelperArmed && lastBootCount >= 0 && currentBootCount > lastBootCount

    fun readBootCount(ctx: Context): Int = runCatching {
        Settings.Global.getInt(ctx.contentResolver, Settings.Global.BOOT_COUNT, -1)
    }.getOrDefault(-1)

    fun isArmed(app: TetherApp): Boolean =
        app.prefs.getBoolean("adb_paired", false) || app.prefs.getBoolean(Adb.PREF_LEGACY, false)

    fun isDeadAfterReboot(app: TetherApp): Boolean =
        app.prefs.getBoolean(PREF_DEAD_AFTER_REBOOT, false)

    /** Called from BootReceiver on BOOT_COMPLETED / LOCKED_BOOT_COMPLETED. */
    fun markBooted(app: TetherApp) {
        val armed = isArmed(app)
        val boot = readBootCount(app)
        app.prefs.edit().apply {
            if (armed) putBoolean(PREF_DEAD_AFTER_REBOOT, true)
            if (boot >= 0) putInt(PREF_LAST_BOOT_COUNT, boot)
        }.apply()
    }

    /** Called when the shell helper completes its HELLO handshake. */
    fun markAlive(app: TetherApp) {
        val boot = readBootCount(app)
        val needClear = app.prefs.getBoolean(PREF_DEAD_AFTER_REBOOT, false)
        val lastBoot = app.prefs.getInt(PREF_LAST_BOOT_COUNT, -1)
        if (!needClear && (boot < 0 || boot == lastBoot)) return
        app.prefs.edit().apply {
            putBoolean(PREF_DEAD_AFTER_REBOOT, false)
            if (boot >= 0) putInt(PREF_LAST_BOOT_COUNT, boot)
        }.apply()
    }

    /**
     * Catches reboots even when an OEM delayed or suppressed BOOT_COMPLETED: if BOOT_COUNT advanced
     * since the helper was last seen alive and the helper is not connected, flag DEAD_AFTER_REBOOT.
     */
    fun checkBootCountOnStart(app: TetherApp, helperConnected: Boolean): Boolean {
        val boot = readBootCount(app)
        if (boot < 0) return isDeadAfterReboot(app)
        val last = app.prefs.getInt(PREF_LAST_BOOT_COUNT, -1)
        val armed = isArmed(app)
        if (helperConnected) {
            markAlive(app)
            return false
        }
        if (detectReboot(last, boot, armed)) {
            app.prefs.edit()
                .putBoolean(PREF_DEAD_AFTER_REBOOT, true)
                .putInt(PREF_LAST_BOOT_COUNT, boot)
                .apply()
            return true
        }
        if (last < 0) {
            app.prefs.edit().putInt(PREF_LAST_BOOT_COUNT, boot).apply()
        }
        return isDeadAfterReboot(app)
    }
}
