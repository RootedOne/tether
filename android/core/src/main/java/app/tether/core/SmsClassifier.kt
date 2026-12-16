package app.tether.core

/** Auto-categorization buckets for SMS inbox filtering and notification muting, matching Swift `SmsCategory`. */
enum class SmsCategory { ALL, PERSONAL, BANKING, OTP, ADS }

/** Cached classification and OTP extraction result for one SMS message. */
data class SmsAnalysis(
    val category: SmsCategory,
    val otpCode: String?,
    val bodyHash: Long,
)

/**
 * Pure Iranian + general SMS classifier and deterministic 64-bit FNV-1a body hasher,
 * mirroring Swift `SmsClassifier` (`ios/TetherCore/Sources/TetherCore/SmsClassifier.swift`).
 */
object SmsClassifier {
    private const val FNV_OFFSET = -0x340d631b7bdddcdbL // 0xcbf29ce484222325UL
    private const val FNV_PRIME = 0x100000001b3L

    private val adPhrases = listOf(
        "لغو۱۱", "لغو ۱۱", "لغو11", "لغو 11", "لغو=11", "لغو:11", "لغو=۱۱", "لغو:۱۱",
        "ارسال عدد 11", "ارسال عدد ۱۱", "لغو ارسال", "لغو پیامک",
    ).map { TextFold.fold(TextFold.normalizeDigits(it)) }

    private val adKeywords = listOf(
        "تخفیف", "جشنواره", "قرعه کشی", "قرعه‌کشی", "پیشنهاد ویژه", "فروش ویژه",
        "خرید اقساطی", "کد تخفیف", "تبلیغ", "جایزه", "قرعه", "حراج",
    ).map { TextFold.fold(it) }

    private val promoShortcodePrefixes = listOf(
        "1000", "2000", "3000", "5000", "9000",
        "981000", "982000", "983000", "985000", "989000",
    )

    private val bankNames = listOf(
        "بانک", "بانك", "ملی", "ملت", "صادرات", "سامان", "پاسارگاد", "تجارت", "سپه",
        "کشاورزی", "مسکن", "رفاه", "شهر", "اقتصاد نوین", "پارسیان", "سینا", "آینده",
        "کارآفرین", "کارافرین", "رسالت", "بلوبانک", "بلو بانک", "بلو", "ویپاد", "دی",
        "پست بانک", "گردشگری", "ایران زمین", "شاپرک", "شبا",
        "melli", "mellat", "saman", "pasargad", "tejarat", "saderat", "sepah", "parsian", "blubank", "bank",
    ).map { TextFold.fold(it) }

    private val transactionMarkers = listOf(
        "واریز", "برداشت", "مانده", "موجودی", "انتقال وجه", "کارت به کارت",
        "خرید اینترنتی", "پرداخت قبض", "تراکنش", "حساب", "شماره کارت",
        "ریال", "تومان", "تومن", "irr", "irt",
    ).map { TextFold.fold(it) }

    /** Deterministic 64-bit FNV-1a hash over UTF-8 bytes, bit-identical to Swift `SmsClassifier.hashBody`. */
    fun hashBody(body: String): Long {
        var hash = FNV_OFFSET
        for (b in body.toByteArray(Charsets.UTF_8)) {
            hash = hash xor (b.toLong() and 0xffL)
            hash *= FNV_PRIME
        }
        return hash
    }

    fun analyze(sender: String, body: String): SmsAnalysis {
        val normalized = TextFold.normalizeDigits(body)
        val folded = TextFold.fold(normalized)
        val senderClean = TextFold.normalizeDigits(sender).trim().replace("+", "")

        val otp = OtpExtractor.extract(body)
        val hasBank = containsAny(folded, bankNames)
        val hasTx = containsAny(folded, transactionMarkers)
        val hasAdUnsubscribe = containsAny(folded, adPhrases)
        val hasPromoCue = containsAny(folded, adKeywords)
        val isShortcode = promoShortcodePrefixes.any { senderClean.startsWith(it) }

        val category = when {
            hasAdUnsubscribe -> if (otp != null && !hasPromoCue) SmsCategory.OTP else SmsCategory.ADS
            isShortcode && hasPromoCue && !hasTx && otp == null -> SmsCategory.ADS
            otp != null -> SmsCategory.OTP
            (hasBank && hasTx) || (hasTx && (containsAmountUnit(folded) || containsCardOrAccount(folded))) || hasStrongBankTx(folded) ->
                SmsCategory.BANKING
            else -> SmsCategory.PERSONAL
        }
        return SmsAnalysis(category = category, otpCode = otp, bodyHash = hashBody(body))
    }

    fun classify(sender: String, body: String): SmsCategory = analyze(sender, body).category

    private fun containsAny(text: String, terms: List<String>): Boolean = terms.any { it in text }

    private fun containsAmountUnit(text: String): Boolean =
        "ریال" in text || "تومان" in text || "تومن" in text || "irr" in text || "irt" in text

    private fun containsCardOrAccount(text: String): Boolean =
        "کارت" in text || "حساب" in text || "شبا" in text || "مانده" in text || "موجودی" in text

    private fun hasStrongBankTx(text: String): Boolean =
        ("واریز" in text || "برداشت" in text) && ("مانده" in text || "موجودی" in text || "بانک" in text)
}
