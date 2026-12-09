package app.tether.adb

import app.tether.core.ext.HelperHealthState
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class HelperHealthTest {
    @Test fun classifiesAllHelperHealthStates() {
        assertEquals(
            HelperHealthState.ALIVE,
            HelperHealth.classify(helperConnected = true, deadAfterReboot = true, adbPaired = true, tcpArmed = false),
        )
        assertEquals(
            HelperHealthState.DEAD_AFTER_REBOOT,
            HelperHealth.classify(helperConnected = false, deadAfterReboot = true, adbPaired = true, tcpArmed = false),
        )
        assertEquals(
            HelperHealthState.DEAD_AFTER_REBOOT,
            HelperHealth.classify(helperConnected = false, deadAfterReboot = true, adbPaired = false, tcpArmed = true),
        )
        assertEquals(
            HelperHealthState.UNPAIRED,
            HelperHealth.classify(helperConnected = false, deadAfterReboot = false, adbPaired = false, tcpArmed = false),
        )
        assertEquals(
            HelperHealthState.UNPAIRED,
            HelperHealth.classify(helperConnected = false, deadAfterReboot = true, adbPaired = false, tcpArmed = false),
        )
        assertEquals(
            HelperHealthState.STOPPED,
            HelperHealth.classify(helperConnected = false, deadAfterReboot = false, adbPaired = true, tcpArmed = false),
        )
    }

    @Test fun detectsRebootOnlyWhenBootCountAdvancesAndHelperWasArmed() {
        assertFalse(HelperHealth.detectReboot(lastBootCount = -1, currentBootCount = 3, hadHelperArmed = true))
        assertFalse(HelperHealth.detectReboot(lastBootCount = 3, currentBootCount = 3, hadHelperArmed = true))
        assertFalse(HelperHealth.detectReboot(lastBootCount = 3, currentBootCount = 4, hadHelperArmed = false))
        assertTrue(HelperHealth.detectReboot(lastBootCount = 3, currentBootCount = 4, hadHelperArmed = true))
    }
}
