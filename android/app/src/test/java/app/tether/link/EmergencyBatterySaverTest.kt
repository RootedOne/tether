package app.tether.link

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class EmergencyBatterySaverTest {
    @Test fun entersSurvivalModeAtThresholdWhenDischargingAndRestoresWithHysteresis() {
        val cfg = EmergencyBatterySaver.Config(enabled = true, thresholdPct = 15, autoRestore = true)
        var st = EmergencyBatterySaver.State()

        // 16% while discharging: stays inactive
        var res = EmergencyBatterySaver.evaluate(cfg, st, batteryPct = 16, charging = false, hotspotCurrentlyOn = true)
        st = res.first
        assertEquals(EmergencyBatterySaver.Action.NONE, res.second)
        assertFalse(st.active)

        // 15% while charging: does not enter survival mode
        res = EmergencyBatterySaver.evaluate(cfg, st, batteryPct = 15, charging = true, hotspotCurrentlyOn = true)
        st = res.first
        assertEquals(EmergencyBatterySaver.Action.NONE, res.second)
        assertFalse(st.active)

        // 15% while discharging: enters survival mode & remembers hotspot was on
        res = EmergencyBatterySaver.evaluate(cfg, st, batteryPct = 15, charging = false, hotspotCurrentlyOn = true)
        st = res.first
        assertEquals(EmergencyBatterySaver.Action.ENTER_SURVIVAL, res.second)
        assertTrue(st.active)
        assertTrue(st.restoreHotspotOnExit)

        // Charging at 15%..19% (inside 15 + 5% hysteresis window): remains in survival mode
        for (pct in 15..19) {
            res = EmergencyBatterySaver.evaluate(cfg, st, batteryPct = pct, charging = true, hotspotCurrentlyOn = false)
            st = res.first
            assertEquals("pct=$pct must stay inside hysteresis", EmergencyBatterySaver.Action.NONE, res.second)
            assertTrue(st.active)
        }

        // Charging reaches 20% (threshold + 5%): auto-restores
        res = EmergencyBatterySaver.evaluate(cfg, st, batteryPct = 20, charging = true, hotspotCurrentlyOn = false)
        st = res.first
        assertEquals(EmergencyBatterySaver.Action.AUTO_RESTORE, res.second)
        assertFalse(st.active)
    }

    @Test fun offersOneTapRestoreWhenAutoRestoreDisabled() {
        val cfg = EmergencyBatterySaver.Config(enabled = true, thresholdPct = 20, autoRestore = false)
        var st = EmergencyBatterySaver.State()

        val enter = EmergencyBatterySaver.evaluate(cfg, st, batteryPct = 18, charging = false, hotspotCurrentlyOn = true)
        st = enter.first
        assertEquals(EmergencyBatterySaver.Action.ENTER_SURVIVAL, enter.second)

        val offer = EmergencyBatterySaver.evaluate(cfg, st, batteryPct = 25, charging = true, hotspotCurrentlyOn = false)
        st = offer.first
        assertEquals(EmergencyBatterySaver.Action.OFFER_RESTORE, offer.second)
        assertTrue(st.active)
        assertTrue(st.restoreOffered)

        // Second tick while still plugged does not repeat OFFER_RESTORE
        val repeat = EmergencyBatterySaver.evaluate(cfg, st, batteryPct = 26, charging = true, hotspotCurrentlyOn = false)
        assertEquals(EmergencyBatterySaver.Action.NONE, repeat.second)

        // Unplugging clears restoreOffered
        val unplugged = EmergencyBatterySaver.evaluate(cfg, repeat.first, batteryPct = 25, charging = false, hotspotCurrentlyOn = false)
        assertFalse(unplugged.first.restoreOffered)
    }

    @Test fun manualOverrideSuppressesImmediateRetriggerUntilAboveHysteresis() {
        val cfg = EmergencyBatterySaver.Config(enabled = true, thresholdPct = 15, autoRestore = true)
        val entered = EmergencyBatterySaver.evaluate(cfg, EmergencyBatterySaver.State(), 12, charging = false, hotspotCurrentlyOn = true).first
        var st = EmergencyBatterySaver.onManualHotspotEnable(entered)
        assertFalse(st.active)
        assertTrue(st.suppressedUntilAbove)

        // Still discharging at 12% or 19%: stays suppressed so user isn't fought immediately
        for (pct in listOf(12, 15, 19)) {
            val res = EmergencyBatterySaver.evaluate(cfg, st, pct, charging = false, hotspotCurrentlyOn = true)
            st = res.first
            assertEquals(EmergencyBatterySaver.Action.NONE, res.second)
            assertFalse(st.active)
        }

        // Climbs to >= 20%, clearing suppression, then drops back to 15% -> triggers again
        st = EmergencyBatterySaver.evaluate(cfg, st, 20, charging = false, hotspotCurrentlyOn = true).first
        assertFalse(st.suppressedUntilAbove)
        val retrigger = EmergencyBatterySaver.evaluate(cfg, st, 15, charging = false, hotspotCurrentlyOn = true)
        assertEquals(EmergencyBatterySaver.Action.ENTER_SURVIVAL, retrigger.second)
        assertTrue(retrigger.first.active)
    }

    @Test fun deadHelperDegradesWithoutRetryLoopsAndPromptsManualHotspotShutoff() {
        val cfg = EmergencyBatterySaver.Config(enabled = true, thresholdPct = 15, autoRestore = true)
        var st = EmergencyBatterySaver.State()

        // Hit 15% with helper offline while hotspot was on: enters survival, flags manual shutoff, does not claim auto-restore
        val enter = EmergencyBatterySaver.evaluate(cfg, st, batteryPct = 15, charging = false, hotspotCurrentlyOn = true, helperAvailable = false)
        st = enter.first
        assertEquals(EmergencyBatterySaver.Action.ENTER_SURVIVAL, enter.second)
        assertTrue(st.active)
        assertFalse(st.restoreHotspotOnExit)
        assertTrue(st.manualHotspotShutoffRequired)

        // Subsequent battery drops (14%, 13%) with helper still dead emit NONE (no retry loop)
        for (pct in listOf(14, 13, 10)) {
            val tick = EmergencyBatterySaver.evaluate(cfg, st, batteryPct = pct, charging = false, hotspotCurrentlyOn = true, helperAvailable = false)
            st = tick.first
            assertEquals(EmergencyBatterySaver.Action.NONE, tick.second)
            assertTrue(st.active)
            assertTrue(st.manualHotspotShutoffRequired)
        }

        // If helper was connected initially but helper.net("hotspot", false) failed, onHotspotDisableFailed clears auto-restore & prompts manual shutoff
        val liveEnter = EmergencyBatterySaver.evaluate(cfg, EmergencyBatterySaver.State(), 15, charging = false, hotspotCurrentlyOn = true, helperAvailable = true).first
        assertTrue(liveEnter.restoreHotspotOnExit)
        val failed = EmergencyBatterySaver.onHotspotDisableFailed(liveEnter)
        assertFalse(failed.restoreHotspotOnExit)
        assertTrue(failed.manualHotspotShutoffRequired)

        // Manual restore or auto-restore clears manualHotspotShutoffRequired
        val cleared = EmergencyBatterySaver.onManualRestore(failed)
        assertFalse(cleared.active)
        assertFalse(cleared.manualHotspotShutoffRequired)
    }

    @Test fun mapTelemetryServiceNormalizesAllStates() {
        assertEquals("in", Hub.mapTelemetryService("in"))
        assertEquals("out", Hub.mapTelemetryService("out"))
        assertEquals("out", Hub.mapTelemetryService("none"))
        assertEquals("emergency", Hub.mapTelemetryService("emergency"))
        assertEquals("off", Hub.mapTelemetryService("off"))
        assertEquals("in", Hub.mapTelemetryService(null))
    }

    @Test fun manualSuppressionPersistsAcrossReloadAndClearsAboveRestoreThreshold() {
        val backing = mutableMapOf<String, Any?>()
        val prefs = java.lang.reflect.Proxy.newProxyInstance(
            android.content.SharedPreferences::class.java.classLoader,
            arrayOf(android.content.SharedPreferences::class.java),
        ) { _, method, args ->
            when (method.name) {
                "getBoolean" -> (backing[args[0] as String] as? Boolean) ?: (args[1] as Boolean)
                "getInt" -> (backing[args[0] as String] as? Int) ?: (args[1] as Int)
                "edit" -> {
                    val staged = mutableMapOf<String, Any?>()
                    lateinit var editor: android.content.SharedPreferences.Editor
                    editor = java.lang.reflect.Proxy.newProxyInstance(
                        android.content.SharedPreferences.Editor::class.java.classLoader,
                        arrayOf(android.content.SharedPreferences.Editor::class.java),
                    ) { _, em, ea ->
                        when (em.name) {
                            "putBoolean", "putInt" -> { staged[ea[0] as String] = ea[1]; editor }
                            "apply" -> { backing.putAll(staged); null }
                            "commit" -> { backing.putAll(staged); true }
                            else -> editor
                        }
                    } as android.content.SharedPreferences.Editor
                    editor
                }
                else -> null
            }
        } as android.content.SharedPreferences

        val cfg = EmergencyBatterySaver.Config(enabled = true, thresholdPct = 15, autoRestore = true)
        val entered = EmergencyBatterySaver.evaluate(cfg, EmergencyBatterySaver.State(), 14, charging = false, hotspotCurrentlyOn = true).first
        val restored = EmergencyBatterySaver.onManualRestore(entered)
        assertTrue(restored.suppressedUntilAbove)
        EmergencyBatterySaver.saveState(prefs, restored, sync = true)
        assertEquals(true, backing[EmergencyBatterySaver.PREF_SUPPRESSED])

        // Simulated process restart while still discharging at <= threshold
        val reloaded = EmergencyBatterySaver.loadState(prefs)
        assertFalse(reloaded.active)
        assertTrue(reloaded.suppressedUntilAbove)
        val afterRestart = EmergencyBatterySaver.evaluate(cfg, reloaded, 13, charging = false, hotspotCurrentlyOn = true)
        assertEquals(EmergencyBatterySaver.Action.NONE, afterRestart.second)
        assertFalse(afterRestart.first.active)
        assertTrue(afterRestart.first.suppressedUntilAbove)

        // Recovery above restoreThreshold (20%) clears suppression and persists false
        val recovered = EmergencyBatterySaver.evaluate(cfg, afterRestart.first, 20, charging = false, hotspotCurrentlyOn = true).first
        assertFalse(recovered.suppressedUntilAbove)
        EmergencyBatterySaver.saveState(prefs, recovered, sync = true)
        assertFalse(EmergencyBatterySaver.loadState(prefs).suppressedUntilAbove)

        // Subsequent drop to 15% re-arms survival mode
        val retriggered = EmergencyBatterySaver.evaluate(cfg, EmergencyBatterySaver.loadState(prefs), 15, charging = false, hotspotCurrentlyOn = true)
        assertEquals(EmergencyBatterySaver.Action.ENTER_SURVIVAL, retriggered.second)
        assertTrue(retriggered.first.active)
    }
}
