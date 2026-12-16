package app.tether.client

import app.tether.client.model.SmsAnalysisCache
import app.tether.core.Sms
import app.tether.core.SmsCategory
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.util.concurrent.Executor

class SmsAnalysisCacheTest {
    @get:Rule val tmp = TemporaryFolder()
    private val inline = Executor { it.run() }

    private fun sms(id: Long, addr: String, body: String) = Sms(id, id, addr, body, 1_000L + id, 1, false, 1)

    @Test fun cachesPersistsInvalidatesOnHashChangePrunesAndClears() {
        val file = File(tmp.root, "sms-analysis-cache.json")
        val cache = SmsAnalysisCache(file, worker = inline, saveDelayMs = 0L)
        val m1 = sms(1, "BluBank", "رمز پویا: ۱۲۳۴۵۶")
        val m2 = sms(2, "50004000", "تخفیف ویژه لغو۱۱")
        assertNull(cache.get(m1))

        val a1 = cache.analyzeNow(m1)
        assertEquals(SmsCategory.OTP, a1.category)
        assertEquals("123456", a1.otpCode)
        assertEquals(a1, cache.get(m1))

        var ready = 0
        cache.warm(listOf(m1, m2)) { ready++ }
        assertEquals(1, ready)
        assertEquals(SmsCategory.ADS, cache.get(m2)?.category)

        // Second warm with identical bodies does not invoke onReady again.
        cache.warm(listOf(m1, m2)) { ready++ }
        assertEquals(1, ready)

        // Body mutation on the same id invalidates cache via FNV-1a bodyHash.
        val m1Edited = sms(1, "BluBank", "سلام")
        assertNull(cache.get(m1Edited))
        assertEquals(SmsCategory.PERSONAL, cache.analyzeNow(m1Edited).category)

        // Persistence round trip.
        cache.flushNow()
        val reloaded = SmsAnalysisCache(file, worker = inline, saveDelayMs = 0L)
        assertEquals(SmsCategory.ADS, reloaded.get(m2)?.category)
        assertEquals(SmsCategory.PERSONAL, reloaded.get(m1Edited)?.category)

        // Prune slack (add > 500 entries then warm with empty/1 list).
        val many = (10L..530L).map { sms(it, "Shop", "سلام $it") }
        reloaded.warm(many) {}
        assertNotNull(reloaded.get(many.first()))
        reloaded.warm(listOf(m2)) {}
        assertNull(reloaded.get(many.first()))
        assertNotNull(reloaded.get(m2))

        // Clear removes memory and file.
        reloaded.clear()
        assertNull(reloaded.get(m2))
        assertEquals(false, file.exists())
    }
}
