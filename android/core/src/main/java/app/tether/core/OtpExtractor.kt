package app.tether.core

import java.text.Normalizer

/** Digit normalization and accent/Arabic-Persian variant folding shared across JVM modules. */
object TextFold {
    private val combiningMarks = Regex("""\p{Mn}+""")
    private val variants = listOf(
        'ي' to 'ی', 'ى' to 'ی', 'ك' to 'ک', 'ة' to 'ه',
        'أ' to 'ا', 'إ' to 'ا', 'آ' to 'ا',
    )

    /** Converts Persian (`۰-۹`) and Arabic-Indic (`٠-٩`) digits to ASCII `0-9`. */
    fun normalizeDigits(s: String): String {
        var changed = false
        for (i in s.indices) {
            val c = s[i]
            if (c in '۰'..'۹' || c in '٠'..'٩') { changed = true; break }
        }
        if (!changed) return s
        return buildString(s.length) {
            for (c in s) append(
                when (c) {
                    in '۰'..'۹' -> '0' + (c - '۰')
                    in '٠'..'٩' -> '0' + (c - '٠')
                    else -> c
                }
            )
        }
    }

    /** Case-, diacritic-, width-, and Arabic/Persian-variant-folded string matching Swift `SearchText.fold`. */
    fun fold(s: String): String {
        val lower = s.lowercase()
        var t = if (Normalizer.isNormalized(lower, Normalizer.Form.NFD)) lower
        else Normalizer.normalize(lower, Normalizer.Form.NFD)
        t = combiningMarks.replace(t, "")
        if (!Normalizer.isNormalized(t, Normalizer.Form.NFKC)) {
            t = Normalizer.normalize(t, Normalizer.Form.NFKC)
        }
        return buildString(t.length) {
            for (c in t) {
                if (c == '\u200C' || c == '\u200F') continue
                val mapped = variants.firstOrNull { it.first == c }?.second ?: c
                append(mapped)
            }
        }
    }
}

/**
 * Finds a one-time code in an SMS body (4–8 digits, preferring ones near code keywords).
 * Mirrors TetherCore's `OTPExtractor` (`ios/TetherCore/Sources/TetherCore/Util.swift`); both are held to
 * `protocol/vectors.json` › `otp`.
 */
object OtpExtractor {
    private val keywords = listOf(
        "code", "otp", "pin", "password", "passcode", "verification", "one-time", "one time", "security code",
        "رمز دوم پویا", "رمز پویا", "رمز دوم", "رمز یکبار مصرف", "کد تایید", "کد تأیید",
        "کد ورود", "کد فعالسازی", "کد فعال\u200Cسازی", "کد امنیتی", "کد احراز",
        "کد", "رمز", "تایید", "تأیید", "پویا", "یکبار", "یک بار", "یک\u200Cبار", "کلمه عبور", "گذرواژه",
    )
    private val notCode = listOf(
        "ریال", "تومان", "تومن", "مبلغ", "مانده", "موجودی", "برداشت", "واریز", "rial", "toman", "irr", "irt",
        "amount", "balance", "usd", "$", "€", "شماره کارت", "کارت", "card", "حساب", "account", "شبا", "iban",
        "تاریخ", "date", "ساعت", "time", "ثانیه", "دقیقه", "seconds", "minutes", "sec", "min",
        "تلفن", "موبایل", "همراه", "phone", "tel",
    )
    private val units = listOf(
        "ریال", "تومان", "تومن", "rial", "toman", "irr", "irt", "usd", "$", "€", "ثانیه", "دقیقه", "sec", "min",
    )

    // Android's ICU does not accept (?U). Spell out Unicode digits and whitespace explicitly.
    private const val SPACE = """\p{Z}\x{0009}-\x{000D}\x{0085}"""
    private val candidate = Regex(
        """(?<![\p{Nd}+*/.,،٫٬\$€])(?<!\p{Nd}[-:$SPACE])(?:\p{Nd}{3}[-$SPACE]\p{Nd}{3}|\p{Nd}{4,8})""" +
            """(?![\p{Nd}*/٫٬])(?![:.,،]\p{Nd})(?![-$SPACE]\p{Nd})"""
    )

    fun normalizeDigits(s: String): String = TextFold.normalizeDigits(s)

    fun extract(body: String): String? {
        val text = normalizeDigits(body)
        // Lower-cased char by char so UTF-16 indexes stay aligned with `text`.
        val lower = String(CharArray(text.length) { text[it].lowercaseChar() })
        val keywordStarts = mutableListOf<Int>()
        val keywordEnds = mutableListOf<Int>()
        for (k in keywords) {
            var from = 0
            while (true) {
                val at = lower.indexOf(k, from)
                if (at < 0) break
                from = at + k.length
                if (k[0] in 'a'..'z' && at > 0 && lower[at - 1].isLetter()) continue
                keywordStarts += at
                keywordEnds += at + k.length
            }
        }
        if (keywordEnds.isEmpty()) return null

        var bestScore = Int.MIN_VALUE
        var bestCode: String? = null
        for (m in candidate.findAll(text)) {
            val start = m.range.first
            val end = m.range.last + 1
            val code = buildString(8) { for (ch in m.value) if (ch.isDigit()) append(ch) }
            if (code.length !in 4..8) continue
            val before = lower.substring((start - 14).coerceAtLeast(0), start)
            val after = lower.substring(end, (end + 14).coerceAtMost(lower.length))
            val nearBefore = before.takeLast(11).substringAfterLast('\n')
            val nearAfter = after.take(11).substringBefore('\n')
            if (before.endsWith("*-") || before.endsWith("*") || after.startsWith("-*") || after.startsWith("*")) continue
            if (notCode.any { it in nearBefore } || units.any { it in nearAfter }) {
                if (keywordEnds.none { start - it in 0..4 }) continue
            }
            var score = if (code.length in 5..6) 3 else 1
            keywordEnds.asSequence().map { start - it }.filter { it >= 0 }.minOrNull()?.let {
                score += if (it <= 3) 6 else if (it <= 30) 4 else 1
            }
            keywordStarts.asSequence().map { it - end }.filter { it >= 0 }.minOrNull()?.let {
                if (it <= 30) score += 2
            }
            if (bestCode == null || score > bestScore) {
                bestScore = score
                bestCode = code
            }
        }
        return bestCode
    }
}
