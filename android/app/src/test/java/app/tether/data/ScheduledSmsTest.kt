package app.tether.data

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** Scheduled texts on the Android phone: what is accepted, what is due, when the alarm is for. */
class ScheduledSmsTest {
    private val now = 1_764_300_000_000L
    private fun s(id: String, at: Long, err: String? = null) = Scheduled(id, "+10000000001", "hi", at, null, err)

    @Test fun dueAreTheReachedOnesNotFailed() {
        val items = listOf(s("a", now + 60_000), s("b", now - 5), s("c", now - 10, err = "error 1"), s("d", now))
        assertEquals(listOf("b", "d"), ScheduleRules.due(items, now).map { it.id })
    }

    @Test fun aTextLongPastItsTimeIsMissedNotSentLate() {
        // The phone was off over the text's time: after a reboot it is not sent hours late.
        val items = listOf(s("late", now - Scheduled.LATE_MS - 1), s("justLate", now - Scheduled.LATE_MS), s("soon", now + 1))
        assertEquals(listOf("late"), ScheduleRules.missed(items, now).map { it.id })
        assertEquals(listOf("justLate"), ScheduleRules.due(items, now).map { it.id })
        assertEquals("a failed one is not missed again", emptyList<String>(),
            ScheduleRules.missed(listOf(s("x", now - 2 * Scheduled.LATE_MS, err = Scheduled.MISSED)), now).map { it.id })
    }

    @Test fun theAlarmIsForTheEarliestNotFailed() {
        assertEquals(now + 60_000, ScheduleRules.next(listOf(s("a", now + 120_000), s("b", now + 60_000), s("c", now, err = "x"))))
        assertNull(ScheduleRules.next(listOf(s("c", now, err = "x"))))
    }

    @Test fun theSameIdReplaces() {
        val l = ScheduleRules.put(listOf(s("a", now + 10), s("b", now + 20)), s("a", now + 30))
        assertEquals(listOf("b" to now + 20, "a" to now + 30), l.map { it.id to it.at })
    }

    @Test fun refusesBadBodies() {
        fun b(id: String = "x", to: String = "+1", body: String = "hi", at: Long = now + 1000) =
            JSONObject().put("id", id).put("to", to).put("body", body).put("at", at)
        assertNull(Scheduled.invalid(b(), now))
        assertNull("a past time is sent at once", Scheduled.invalid(b(at = now - 1000), now))
        assertEquals("bad id", Scheduled.invalid(b(id = ""), now))
        assertEquals("empty recipient", Scheduled.invalid(b(to = " "), now))
        assertEquals("empty text", Scheduled.invalid(b(body = ""), now))
        assertNull(Scheduled.invalid(b(body = "x".repeat(5000)), now))
        assertEquals("text too long", Scheduled.invalid(b(body = "x".repeat(5001)), now))
        assertNull(Scheduled.invalid(b(at = now + 400L * 24 * 3600 * 1000), now))
        assertEquals("bad time", Scheduled.invalid(b(at = now + 400L * 24 * 3600 * 1000 + 1), now))
        assertEquals("bad time", Scheduled.invalid(b(at = now + 401L * 24 * 3600 * 1000), now))
        assertNull(Scheduled.invalid(b(), now, pendingCount = Scheduled.MAX_PENDING - 1))
        assertEquals("too many scheduled texts", Scheduled.invalid(b(), now, pendingCount = Scheduled.MAX_PENDING))
        assertNull("replacing an existing id succeeds at cap",
            Scheduled.invalid(b(), now, pendingCount = Scheduled.MAX_PENDING, isReplacement = true))
    }

    @Test fun jsonRoundTrip() {
        val x = Scheduled("id1", "+1", "body", now, 2, "error 1")
        assertEquals(x, Scheduled.of(x.json()))
        assertEquals(Scheduled("id2", "+1", "b", now, null), Scheduled.of(JSONObject().put("id", "id2").put("to", "+1").put("body", "b").put("at", now)))
    }

    @Test fun exactAlarmPolicyDecidesPromptAndMode() {
        assertEquals(ArmMode.NONE, ExactAlarmPolicy.chooseMode(sdkInt = 33, canScheduleExact = false, hasNext = false))
        assertEquals(ArmMode.EXACT, ExactAlarmPolicy.chooseMode(sdkInt = 30, canScheduleExact = false, hasNext = true))
        assertEquals(ArmMode.INEXACT_FALLBACK, ExactAlarmPolicy.chooseMode(sdkInt = 33, canScheduleExact = false, hasNext = true))
        assertEquals(ArmMode.EXACT, ExactAlarmPolicy.chooseMode(sdkInt = 33, canScheduleExact = true, hasNext = true))
        org.junit.Assert.assertFalse(ExactAlarmPolicy.needsPermissionPrompt(sdkInt = 30, canScheduleExact = false))
        org.junit.Assert.assertTrue(ExactAlarmPolicy.needsPermissionPrompt(sdkInt = 31, canScheduleExact = false))
        org.junit.Assert.assertFalse(ExactAlarmPolicy.needsPermissionPrompt(sdkInt = 31, canScheduleExact = true))
    }
}
