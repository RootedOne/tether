package app.tether.core

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class SmsClassifierTest {
    @Test fun fnv1aHashMatchesSwiftVectors() {
        assertEquals(-3750763034362895579L, SmsClassifier.hashBody(""))
        assertEquals(-6615550055289275125L, SmsClassifier.hashBody("hello"))
        assertEquals(1327740126529050972L, SmsClassifier.hashBody("سلام، ساعت ۷ میبینمت"))
        assertEquals(1683559967748804195L, SmsClassifier.hashBody("کد تأیید شما: ۱۲۳۴۵۶"))
        assertNotEquals(SmsClassifier.hashBody("سلام، ساعت ۷ میبینمت"), SmsClassifier.hashBody("سلام، ساعت ۸ میبینمت"))
    }

    @Test fun classifiesAdsBankingOtpAndPersonal() {
        val ad1 = SmsClassifier.analyze("50004000", "جشنواره فروش ویژه تا ۵۰٪ تخفیف! لغو۱۱")
        assertEquals(SmsCategory.ADS, ad1.category)
        assertEquals(SmsClassifier.hashBody("جشنواره فروش ویژه تا ۵۰٪ تخفیف! لغو۱۱"), ad1.bodyHash)

        assertEquals(SmsCategory.ADS, SmsClassifier.classify("983000123", "پیشنهاد ویژه حراج بهاره"))
        assertEquals(SmsCategory.ADS, SmsClassifier.classify("Shop", "ارسال عدد 11 برای عدم دریافت"))

        // Unsubscribe marker + clean OTP without promo copy remains OTP.
        val otpUnsub = SmsClassifier.analyze("3000123", "کد تایید شما: ۴۸۲۹۱۳\nلغو11")
        assertEquals(SmsCategory.OTP, otpUnsub.category)
        assertEquals("482913", otpUnsub.otpCode)

        // Unsubscribe marker + promo copy + code stays ADS.
        assertEquals(SmsCategory.ADS, SmsClassifier.classify("3000123", "کد تخفیف ۵۰٪: ۴۸۲۹۱۳\nلغو۱۱"))

        // Banking
        assertEquals(SmsCategory.BANKING, SmsClassifier.classify("Mellat", "بانک ملت\nبرداشت: ۲۵۰٬۰۰۰ ریال\nمانده: ۱٬۵۰۰٬۰۰۰ ریال"))
        assertEquals(SmsCategory.BANKING, SmsClassifier.classify("+9898700", "واریز: ۵۰۰,۰۰۰ تومان\nحساب: ۱۲۳۴"))
        assertEquals(SmsCategory.BANKING, SmsClassifier.classify("Alert", "مبلغ 120000 IRT از کارت کسر شد"))

        // OTP with Arabic-Indic digits & Persian keywords
        val otpAr = SmsClassifier.analyze("BluBank", "رمز دوم پویا: ٩٨٧٦٥٤\nمبلغ: ۵۰٬۰۰۰ تومان")
        assertEquals(SmsCategory.OTP, otpAr.category)
        assertEquals("987654", otpAr.otpCode)

        // Personal
        val personal = SmsClassifier.analyze("+989120000000", "سلام، ساعت ۷ میبینمت")
        assertEquals(SmsCategory.PERSONAL, personal.category)
        assertNull(personal.otpCode)

        // Generic English carrier message without unsubscribe/Persian promo keywords stays PERSONAL.
        assertEquals(SmsCategory.PERSONAL, SmsClassifier.classify("Irancell", "Get 10 GB for only 50,000 this week!"))
    }

    @Test fun otpExtractorMatchesSharedVectorsAndNegatives() {
        val json = checkNotNull(javaClass.classLoader?.getResourceAsStream("vectors.json"))
            .bufferedReader().use { it.readText() }
        val vectors = JSONObject(json).getJSONArray("otp")
        assertTrue(vectors.length() >= 50)
        for (i in 0 until vectors.length()) {
            val v = vectors.getJSONObject(i)
            val text = v.getString("text")
            val expected = if (v.isNull("code")) null else v.getString("code")
            assertEquals(text, expected, OtpExtractor.extract(text))
        }

        // Additional Phase 1 negatives: masked cards, tuman/IRT, phone numbers, shipping "pin".
        assertNull(OtpExtractor.extract("Your shipping number is 123456"))
        assertNull(OtpExtractor.extract("رمز کارت شماره کارت 6037-****-****-1234"))
        assertNull(OtpExtractor.extract("کد پیگیری مبلغ 450000 تومن"))
        assertNull(OtpExtractor.extract("کد تلفن: 02188776655"))
        assertEquals("012345", OtpExtractor.extract("کد فعال‌سازی شما: ۰۱۲-۳۴۵"))
        assertEquals("123456", OtpExtractor.extract("کد احراز: ١٢٣٤٥٦"))
    }

    @Test fun textFoldNormalizesDigitsAndArabicVariants() {
        assertEquals("0123456789", TextFold.normalizeDigits("۰۱۲۳۴۵۶۷۸۹"))
        assertEquals("0123456789", TextFold.normalizeDigits("٠١٢٣٤٥٦٧٨٩"))
        assertEquals("ascii", TextFold.normalizeDigits("ascii"))
        assertEquals(TextFold.fold("کد تأیید فعال‌سازی"), TextFold.fold("كد تاييد فعالسازی"))
        assertEquals("اینده", TextFold.fold("آینده"))
    }
}
