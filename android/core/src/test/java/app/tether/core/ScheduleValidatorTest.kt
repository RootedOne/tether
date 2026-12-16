package app.tether.core

import app.tether.core.ScheduleValidator.Problem
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class ScheduleValidatorTest {
    private val now = 1_700_000_000_000L

    @Test fun enforcesBoundsAndAllowsSameIdReplacementAtCap() {
        assertEquals(Problem.EMPTY_RECIPIENT, ScheduleValidator.validate("  ", "hi", now + 120_000, now))
        assertEquals(Problem.EMPTY_BODY, ScheduleValidator.validate("+10000000001", "   ", now + 120_000, now))
        assertEquals(Problem.BODY_TOO_LONG, ScheduleValidator.validate("+10000000001", "a".repeat(5_001), now + 120_000, now))
        assertNull(ScheduleValidator.validate("+10000000001", "a".repeat(5_000), now + 60_000, now))
        assertEquals(Problem.IN_PAST, ScheduleValidator.validate("+10000000001", "hi", now + 59_999, now))
        assertNull(ScheduleValidator.validate("+10000000001", "hi", now + ScheduleValidator.MAX_LEAD_MS, now))
        assertEquals(Problem.TOO_FAR, ScheduleValidator.validate("+10000000001", "hi", now + ScheduleValidator.MAX_LEAD_MS + 1, now))
        assertEquals(Problem.QUEUE_FULL, ScheduleValidator.validate("+10000000001", "hi", now + 120_000, now, pendingCount = 50, isReplacement = false))
        assertNull(ScheduleValidator.validate("+10000000001", "hi", now + 120_000, now, pendingCount = 50, isReplacement = true))
    }
}
