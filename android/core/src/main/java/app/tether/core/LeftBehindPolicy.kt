package app.tether.core

/**
 * Pure debounce and suppression state machine for the Left-Behind pocket alert, matching Swift `LeftBehindPolicy`.
 * Fires once per unexpected BLE disconnect lasting past [graceSeconds], and cancels/suppresses alerts on
 * reconnect, manual disconnect, airplane mode, Bluetooth powered off, or unpairing.
 */
class LeftBehindPolicy(
    var enabled: Boolean = true,
    graceSeconds: Int = DEFAULT_GRACE_SECONDS,
) {
    var graceSeconds: Int = graceSeconds.coerceAtLeast(MIN_GRACE_SECONDS)
        set(value) { field = value.coerceAtLeast(MIN_GRACE_SECONDS) }

    var hasBeenConnected: Boolean = false; private set
    var isConnected: Boolean = false; private set
    var pendingScheduledAtMs: Long? = null; private set
    var firedThisEpisode: Boolean = false; private set

    enum class DisconnectReason {
        UNEXPECTED,
        MANUAL_DISCONNECT,
        BLUETOOTH_POWERED_OFF,
        BLUETOOTH_UNAUTHORIZED,
        AIRPLANE_MODE,
        UNPAIRED,
    }

    sealed class Action {
        data object None : Action()
        data class Schedule(val afterSeconds: Int) : Action()
        data object Cancel : Action()
    }

    fun onConnected(): Action {
        hasBeenConnected = true
        isConnected = true
        firedThisEpisode = false
        pendingScheduledAtMs = null
        return Action.Cancel
    }

    fun onDisconnected(reason: DisconnectReason, nowMs: Long = 0L): Action {
        isConnected = false
        if (!enabled || !hasBeenConnected || reason != DisconnectReason.UNEXPECTED) {
            pendingScheduledAtMs = null
            return Action.Cancel
        }
        if (firedThisEpisode || pendingScheduledAtMs != null) return Action.None
        pendingScheduledAtMs = nowMs + graceSeconds * 1000L
        return Action.Schedule(graceSeconds)
    }

    fun onSuppressedStateChanged(suppressed: Boolean): Action {
        if (!suppressed) return Action.None
        pendingScheduledAtMs = null
        return Action.Cancel
    }

    fun onAlertFired() {
        pendingScheduledAtMs = null
        firedThisEpisode = true
    }

    fun resetPairing() {
        hasBeenConnected = false
        isConnected = false
        pendingScheduledAtMs = null
        firedThisEpisode = false
    }

    companion object {
        const val MIN_GRACE_SECONDS = 5
        const val DEFAULT_GRACE_SECONDS = 25
        val GRACE_CHOICES = listOf(15, 25, 45, 60)
    }
}
