package app.tether.core

import app.tether.core.LeftBehindPolicy.Action
import app.tether.core.LeftBehindPolicy.DisconnectReason
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class LeftBehindPolicyTest {
    @Test fun schedulesOncePerUnexpectedDisconnectAndCancelsOnReconnect() {
        val p = LeftBehindPolicy(enabled = true, graceSeconds = 25)
        assertEquals(listOf(15, 25, 45, 60), LeftBehindPolicy.GRACE_CHOICES)
        // Before first connection, disconnect cancels instead of scheduling.
        assertEquals(Action.Cancel, p.onDisconnected(DisconnectReason.UNEXPECTED, 1_000L))

        assertEquals(Action.Cancel, p.onConnected())
        assertTrue(p.hasBeenConnected)
        assertTrue(p.isConnected)

        assertEquals(Action.Schedule(25), p.onDisconnected(DisconnectReason.UNEXPECTED, 10_000L))
        assertEquals(35_000L, p.pendingScheduledAtMs)
        // Duplicate disconnect while pending is a no-op.
        assertEquals(Action.None, p.onDisconnected(DisconnectReason.UNEXPECTED, 12_000L))

        // Reconnect cancels.
        assertEquals(Action.Cancel, p.onConnected())
        assertNull(p.pendingScheduledAtMs)

        // Fire once per episode.
        assertEquals(Action.Schedule(25), p.onDisconnected(DisconnectReason.UNEXPECTED, 20_000L))
        p.onAlertFired()
        assertTrue(p.firedThisEpisode)
        assertNull(p.pendingScheduledAtMs)
        assertEquals(Action.None, p.onDisconnected(DisconnectReason.UNEXPECTED, 25_000L))

        // Next connect resets episode.
        assertEquals(Action.Cancel, p.onConnected())
        assertFalse(p.firedThisEpisode)
    }

    @Test fun suppressesExpectedReasonsDisabledAndPairingReset() {
        val p = LeftBehindPolicy(enabled = true, graceSeconds = 2)
        assertEquals(5, p.graceSeconds) // clamped
        p.graceSeconds = 45
        assertEquals(45, p.graceSeconds)

        p.onConnected()
        for (reason in listOf(
            DisconnectReason.MANUAL_DISCONNECT,
            DisconnectReason.BLUETOOTH_POWERED_OFF,
            DisconnectReason.BLUETOOTH_UNAUTHORIZED,
            DisconnectReason.AIRPLANE_MODE,
            DisconnectReason.UNPAIRED,
        )) {
            assertEquals(Action.Cancel, p.onDisconnected(reason, 1_000L))
            assertNull(p.pendingScheduledAtMs)
        }

        assertEquals(Action.Schedule(45), p.onDisconnected(DisconnectReason.UNEXPECTED, 2_000L))
        assertEquals(Action.None, p.onSuppressedStateChanged(false))
        assertEquals(Action.Cancel, p.onSuppressedStateChanged(true))
        assertNull(p.pendingScheduledAtMs)

        p.enabled = false
        assertEquals(Action.Cancel, p.onDisconnected(DisconnectReason.UNEXPECTED, 3_000L))

        p.enabled = true
        p.resetPairing()
        assertFalse(p.hasBeenConnected)
        assertEquals(Action.Cancel, p.onDisconnected(DisconnectReason.UNEXPECTED, 4_000L))
    }
}
