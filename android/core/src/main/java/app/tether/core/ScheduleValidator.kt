package app.tether.core

/**
 * Shared validation bounds for scheduled SMS (`sms.schedule`), matching `android/app` `Scheduled.invalid`
 * and iOS `ScheduleValidator`.
 */
object ScheduleValidator {
    const val MAX_BODY = 5_000
    const val MIN_LEAD_MS = 60_000L
    const val MAX_LEAD_MS = 400L * 24 * 3600 * 1000
    const val MAX_PENDING = 50

    enum class Problem {
        EMPTY_RECIPIENT,
        EMPTY_BODY,
        BODY_TOO_LONG,
        IN_PAST,
        TOO_FAR,
        QUEUE_FULL,
    }

    fun validate(
        to: String,
        body: String,
        atMs: Long,
        nowMs: Long,
        pendingCount: Int = 0,
        isReplacement: Boolean = false,
    ): Problem? = when {
        to.isBlank() -> Problem.EMPTY_RECIPIENT
        body.isBlank() -> Problem.EMPTY_BODY
        body.length > MAX_BODY -> Problem.BODY_TOO_LONG
        !isReplacement && pendingCount >= MAX_PENDING -> Problem.QUEUE_FULL
        atMs - nowMs < MIN_LEAD_MS -> Problem.IN_PAST
        atMs - nowMs > MAX_LEAD_MS -> Problem.TOO_FAR
        else -> null
    }
}
