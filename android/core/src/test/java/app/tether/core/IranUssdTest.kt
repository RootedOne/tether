package app.tether.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class IranUssdTest {
    @Test fun detectsCarriersAndReturnsPresets() {
        assertEquals(IranCarrier.MCI, IranCarrier.detect("IR-MCI"))
        assertEquals(IranCarrier.MCI, IranCarrier.detect("همراه اول"))
        assertEquals(IranCarrier.MCI, IranCarrier.detect("43211"))
        assertEquals(IranCarrier.IRANCELL, IranCarrier.detect("MTN Irancell"))
        assertEquals(IranCarrier.IRANCELL, IranCarrier.detect("ایرانسل"))
        assertEquals(IranCarrier.IRANCELL, IranCarrier.detect("43235"))
        assertEquals(IranCarrier.RIGHTEL, IranCarrier.detect("RighTel"))
        assertEquals(IranCarrier.RIGHTEL, IranCarrier.detect("رایتل"))
        assertEquals(IranCarrier.RIGHTEL, IranCarrier.detect("43220"))
        assertNull(IranCarrier.detect("Carrier A"))
        assertEquals(IranCarrier.IRANCELL, IranCarrier.detect(listOf("Carrier A", "Irancell")))

        assertEquals(listOf("*140*11#", "*100*0#", "*10#"), UssdPreset.presets(IranCarrier.MCI).map { it.code })
        assertEquals(listOf("*141*1#", "*555*1*4#", "*555#"), UssdPreset.presets(IranCarrier.IRANCELL).map { it.code })
        assertEquals(listOf("*140#", "*144#", "*142#"), UssdPreset.presets(IranCarrier.RIGHTEL).map { it.code })
    }

    @Test fun parsesPersianAndEnglishCarrierReplies() {
        assertNull(IranUssdParser.parse("   "))
        assertNull(IranUssdParser.parse("Welcome to our menu"))

        val mci = IranUssdParser.parse("مشترک گرامی همراه اول، اعتبار اصلی شما ۱۲۵٬۰۰۰ ریال است. اعتبار تا ۱۴۰۵/۰۲/۱۵")!!
        assertEquals(IranCarrier.MCI, mci.carrier)
        assertTrue(mci.shouldDisplaySummary)
        assertEquals("125,000 IRR", mci.items.first { it.id == "balance" }.value)
        assertEquals("1405/02/15", mci.items.first { it.id == "expiry" }.value)

        val mtn = IranUssdParser.parse("Irancell: Remaining balance: 45,000 Rials. Internet remaining: 3.5 GB. Valid until 14 days")!!
        assertEquals(IranCarrier.IRANCELL, mtn.carrier)
        assertTrue(mtn.shouldDisplaySummary)
        assertEquals("45,000 IRR", mtn.items.first { it.id == "balance" }.value)
        assertEquals("3.5 GB", mtn.items.first { it.id == "data" }.value)
        assertEquals("14 days", mtn.items.first { it.id == "expiry" }.value)

        val rgt = IranUssdParser.parse("موجودی: ۱۲٬۰۰۰ تومان\nحجم باقی مانده: ۵۱۲ مگابایت", IranCarrier.RIGHTEL)!!
        assertEquals(IranCarrier.RIGHTEL, rgt.carrier)
        assertEquals("12,000 IRT", rgt.items.first { it.id == "balance" }.value)
        assertEquals("512 MB", rgt.items.first { it.id == "data" }.value)

        // Unit-first fallback & Persian without explicit carrier still displays.
        val persian = IranUssdParser.parse("اعتبار: ۱۰۰٬۰۰۰\nمبلغ به ریال")!!
        assertEquals("100,000", persian.items.first { it.id == "balance" }.value)
        assertTrue(persian.shouldDisplaySummary)

        val unitOnly = IranUssdParser.parse("50000 IRT remaining")!!
        assertEquals("50000 IRT", unitOnly.items.first { it.id == "balance" }.value)
        assertTrue(unitOnly.shouldDisplaySummary)

        val kb = IranUssdParser.parse("بسته اینترنت 250 کیلوبایت")!!
        assertEquals("250 KB", kb.items.first { it.id == "data" }.value)
    }

    @Test fun genericEnglishBalanceDoesNotReplaceRawText() {
        val generic = IranUssdParser.parse("Your balance is 12.50")
        assertNotNull(generic)
        assertNull(generic!!.carrier)
        assertFalse(generic.shouldDisplaySummary)

        val genericData = IranUssdParser.parse("You have 2 GB left")!!
        assertFalse(genericData.shouldDisplaySummary)

        // Same text with an explicit Iranian carrier shows summary.
        val explicit = IranUssdParser.parse("Your balance is 12.50", IranCarrier.MCI)!!
        assertTrue(explicit.shouldDisplaySummary)
    }
}
