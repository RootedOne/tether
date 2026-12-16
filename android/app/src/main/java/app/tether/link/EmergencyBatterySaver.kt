package app.tether.link

import android.content.SharedPreferences

/**
 * Pure hysteresis state machine for Emergency Battery Saver mode.
 * When the pocket SIM phone drops to or below [Config.thresholdPct] while discharging, Tether disables
 * Wi-Fi hotspot (via the uid 2000 helper) and enters BLE-only survival mode to preserve calls & OTPs.
 * Once plugged in above `threshold + HYSTERESIS`, hotspot is automatically restored or offered via one-tap.
 */
object EmergencyBatterySaver {
    const val DEFAULT_THRESHOLD = 15
    const val HYSTERESIS = 5
    val THRESHOLD_CHOICES = intArrayOf(10, 15, 20, 25, 30)

    const val PREF_ENABLED = "eco_enabled"
    const val PREF_THRESHOLD = "eco_threshold"
    const val PREF_AUTO_RESTORE = "eco_auto_restore"
    const val PREF_ACTIVE = "eco_active"
    const val PREF_RESTORE_HOTSPOT = "eco_restore_hotspot"
    const val PREF_RESTORE_OFFERED = "eco_restore_offered"
    const val PREF_MANUAL_HOTSPOT = "eco_manual_hotspot"
    const val PREF_SUPPRESSED = "eco_suppressed"

    data class Config(
        val enabled: Boolean = true,
        val thresholdPct: Int = DEFAULT_THRESHOLD,
        val autoRestore: Boolean = true,
    ) {
        val clampedThreshold: Int get() = thresholdPct.coerceIn(5, 50)
        val restoreThreshold: Int get() = minOf(100, clampedThreshold + HYSTERESIS)
    }

    data class State(
        val active: Boolean = false,
        val restoreHotspotOnExit: Boolean = false,
        val restoreOffered: Boolean = false,
        val suppressedUntilAbove: Boolean = false,
        val manualHotspotShutoffRequired: Boolean = false,
    )

    enum class Action {
        NONE,
        ENTER_SURVIVAL,
        AUTO_RESTORE,
        OFFER_RESTORE,
    }

    fun evaluate(
        config: Config,
        state: State,
        batteryPct: Int,
        charging: Boolean,
        hotspotCurrentlyOn: Boolean,
        helperAvailable: Boolean = true,
    ): Pair<State, Action> {
        if (batteryPct !in 0..100) return state to Action.NONE
        val th = config.clampedThreshold
        val restoreAt = config.restoreThreshold

        if (!config.enabled) {
            return if (state.active || state.restoreOffered || state.suppressedUntilAbove) {
                State() to Action.NONE
            } else {
                state to Action.NONE
            }
        }

        // Clear manual suppression once charging or above threshold + hysteresis.
        val base = if (state.suppressedUntilAbove && (charging || batteryPct >= restoreAt)) {
            state.copy(suppressedUntilAbove = false)
        } else {
            state
        }

        // Enter BLE-only survival mode on low battery while discharging.
        if (!base.active && !base.suppressedUntilAbove && !charging && batteryPct <= th) {
            return State(
                active = true,
                restoreHotspotOnExit = helperAvailable && hotspotCurrentlyOn,
                restoreOffered = false,
                suppressedUntilAbove = false,
                manualHotspotShutoffRequired = !helperAvailable && hotspotCurrentlyOn,
            ) to Action.ENTER_SURVIVAL
        }

        if (!base.active) return base to Action.NONE

        // While active, unplugging clears any pending one-tap restore offer.
        if (!charging) {
            return (if (base.restoreOffered) base.copy(restoreOffered = false) else base) to Action.NONE
        }

        // Charging above threshold + hysteresis: auto-restore or offer one-tap restore.
        if (batteryPct >= restoreAt) {
            return if (config.autoRestore) {
                State(active = false, restoreHotspotOnExit = false, restoreOffered = false, suppressedUntilAbove = false) to Action.AUTO_RESTORE
            } else if (!base.restoreOffered) {
                base.copy(restoreOffered = true) to Action.OFFER_RESTORE
            } else {
                base to Action.NONE
            }
        }

        return base to Action.NONE
    }

    fun onHotspotDisableFailed(state: State): State =
        if (state.active) state.copy(restoreHotspotOnExit = false, manualHotspotShutoffRequired = true) else state

    fun onManualRestore(state: State): State = State(
        active = false,
        restoreHotspotOnExit = false,
        restoreOffered = false,
        suppressedUntilAbove = true,
        manualHotspotShutoffRequired = false,
    )

    fun onManualHotspotEnable(state: State): State = if (state.active) onManualRestore(state) else state

    fun loadConfig(prefs: SharedPreferences): Config = Config(
        enabled = prefs.getBoolean(PREF_ENABLED, true),
        thresholdPct = prefs.getInt(PREF_THRESHOLD, DEFAULT_THRESHOLD).coerceIn(5, 50),
        autoRestore = prefs.getBoolean(PREF_AUTO_RESTORE, true),
    )

    fun saveConfig(prefs: SharedPreferences, config: Config) {
        prefs.edit()
            .putBoolean(PREF_ENABLED, config.enabled)
            .putInt(PREF_THRESHOLD, config.clampedThreshold)
            .putBoolean(PREF_AUTO_RESTORE, config.autoRestore)
            .apply()
    }

    fun loadState(prefs: SharedPreferences): State = State(
        active = prefs.getBoolean(PREF_ACTIVE, false),
        restoreHotspotOnExit = prefs.getBoolean(PREF_RESTORE_HOTSPOT, false),
        restoreOffered = prefs.getBoolean(PREF_RESTORE_OFFERED, false),
        suppressedUntilAbove = prefs.getBoolean(PREF_SUPPRESSED, false),
        manualHotspotShutoffRequired = prefs.getBoolean(PREF_MANUAL_HOTSPOT, false),
    )

    fun saveState(prefs: SharedPreferences, state: State, sync: Boolean = false) {
        val editor = prefs.edit()
            .putBoolean(PREF_ACTIVE, state.active)
            .putBoolean(PREF_RESTORE_HOTSPOT, state.restoreHotspotOnExit)
            .putBoolean(PREF_RESTORE_OFFERED, state.restoreOffered)
            .putBoolean(PREF_SUPPRESSED, state.suppressedUntilAbove)
            .putBoolean(PREF_MANUAL_HOTSPOT, state.manualHotspotShutoffRequired)
        if (sync) editor.commit() else editor.apply()
    }
}
