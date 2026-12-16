package app.tether.core

/** Supported Iranian mobile operators for USSD quick actions and response parsing, matching Swift `IranCarrier`. */
enum class IranCarrier {
    MCI, IRANCELL, RIGHTEL;

    companion object {
        fun detect(carrierName: String): IranCarrier? {
            val folded = TextFold.fold(carrierName)
            if ("mci" in folded || "hamrah" in folded || "همراه اول" in folded || "43211" in folded) return MCI
            if ("irancell" in folded || "mtn" in folded || "ایرانسل" in folded || "43235" in folded) return IRANCELL
            if ("rightel" in folded || "رایتل" in folded || "43220" in folded) return RIGHTEL
            return null
        }

        fun detect(carriers: Iterable<String>): IranCarrier? = carriers.firstNotNullOfOrNull(::detect)
    }
}

enum class UssdPresetKind { BALANCE, INTERNET, RECHARGE }

data class UssdPreset(
    val id: String,
    val carrier: IranCarrier,
    val kind: UssdPresetKind,
    val code: String,
    val titleKey: String,
) {
    companion object {
        fun presets(carrier: IranCarrier): List<UssdPreset> = when (carrier) {
            IranCarrier.MCI -> listOf(
                UssdPreset("mci-bal", IranCarrier.MCI, UssdPresetKind.BALANCE, "*140*11#", "Balance"),
                UssdPreset("mci-net", IranCarrier.MCI, UssdPresetKind.INTERNET, "*100*0#", "Remaining internet"),
                UssdPreset("mci-chg", IranCarrier.MCI, UssdPresetKind.RECHARGE, "*10#", "Recharge & packages"),
            )
            IranCarrier.IRANCELL -> listOf(
                UssdPreset("mtn-bal", IranCarrier.IRANCELL, UssdPresetKind.BALANCE, "*141*1#", "Balance"),
                UssdPreset("mtn-net", IranCarrier.IRANCELL, UssdPresetKind.INTERNET, "*555*1*4#", "Remaining internet"),
                UssdPreset("mtn-chg", IranCarrier.IRANCELL, UssdPresetKind.RECHARGE, "*555#", "Recharge & packages"),
            )
            IranCarrier.RIGHTEL -> listOf(
                UssdPreset("rgt-bal", IranCarrier.RIGHTEL, UssdPresetKind.BALANCE, "*140#", "Balance"),
                UssdPreset("rgt-net", IranCarrier.RIGHTEL, UssdPresetKind.INTERNET, "*144#", "Remaining internet"),
                UssdPreset("rgt-chg", IranCarrier.RIGHTEL, UssdPresetKind.RECHARGE, "*142#", "Recharge & packages"),
            )
        }
    }
}

data class UssdSummary(
    val carrier: IranCarrier?,
    val items: List<Item>,
    val raw: String,
) {
    data class Item(
        val id: String,
        val labelKey: String,
        val value: String,
        val isLtrValue: Boolean = true,
    )

    /** Only display the structured card for Iranian carriers, IRR/IRT amounts, or Persian/Arabic text. */
    val shouldDisplaySummary: Boolean
        get() = carrier != null ||
            items.any { it.value.endsWith(" IRR") || it.value.endsWith(" IRT") } ||
            raw.any { it.code in 0x0600..0x06FF || it.code in 0xFB50..0xFEFF }
}

/** Parses common MCI, Irancell, and Rightel Persian/English USSD outputs, matching Swift `IranUssdParser`. */
object IranUssdParser {
    private const val SPACE = """\p{Z}\x{0009}-\x{000D}\x{0085}"""
    private val amountRe = Regex(
        """(?:اعتبار|موجودی|مانده|شارژ|balance|credit|remaining balance)[^0-9\n]{0,24}([0-9,٬.]+)[$SPACE]*(ریال|تومان|تومن|rials?|toman|irr|irt)?""",
        RegexOption.IGNORE_CASE,
    )
    private val unitFirstAmountRe = Regex(
        """([0-9,٬.]+)[$SPACE]*(ریال|تومان|تومن|rials?|toman|irr|irt)""",
        RegexOption.IGNORE_CASE,
    )
    private val dataRe = Regex(
        """(?:اینترنت|حجم|بسته|باقیمانده|باقی[$SPACE]*مانده|data|internet|remaining|volume)[^0-9\n]{0,28}([0-9,٬.]+)[$SPACE]*(گیگابایت|مگابایت|کیلوبایت|gb|mb|kb)""",
        RegexOption.IGNORE_CASE,
    )
    private val unitDataRe = Regex(
        """([0-9,٬.]+)[$SPACE]*(گیگابایت|مگابایت|gb|mb)""",
        RegexOption.IGNORE_CASE,
    )
    private val expiryRe = Regex(
        """(?:اعتبار تا|تا تاریخ|انقضا|پایان|valid(?:[$SPACE]+until)?|exp(?:iry)?)[^0-9\n]{0,20}([0-9]{2,4}[/-][0-9]{1,2}[/-][0-9]{1,4}|[0-9]+[$SPACE]*(?:روز|days?))""",
        RegexOption.IGNORE_CASE,
    )

    fun parse(raw: String, carrier: IranCarrier? = null): UssdSummary? {
        val trimmed = raw.trim()
        if (trimmed.isEmpty()) return null
        val normalized = TextFold.normalizeDigits(trimmed)
        val detected = carrier ?: IranCarrier.detect(normalized)
        val items = ArrayList<UssdSummary.Item>(3)

        extractBalance(normalized)?.let {
            items += UssdSummary.Item("balance", "Balance", it, isLtrValue = true)
        }
        extractData(normalized)?.let {
            items += UssdSummary.Item("data", "Remaining internet", it, isLtrValue = true)
        }
        expiryRe.find(normalized)?.groupValues?.getOrNull(1)?.takeIf { it.isNotEmpty() }?.let {
            items += UssdSummary.Item("expiry", "Validity", it.trim(), isLtrValue = true)
        }

        if (items.isEmpty()) return null
        return UssdSummary(carrier = detected, items = items, raw = trimmed)
    }

    private fun extractBalance(text: String): String? {
        amountRe.find(text)?.let { m ->
            val num = cleanNumber(m.groupValues[1])
            if (num.isEmpty()) return null
            val unit = m.groupValues.getOrNull(2).orEmpty()
            if (unit.isNotEmpty()) return "$num ${normalizeCurrencyUnit(unit)}"
            unitFirstAmountRe.find(text)?.groupValues?.getOrNull(2)?.takeIf { it.isNotEmpty() }?.let {
                return "$num ${normalizeCurrencyUnit(it)}"
            }
            return num
        }
        unitFirstAmountRe.find(text)?.let { m ->
            return "${cleanNumber(m.groupValues[1])} ${normalizeCurrencyUnit(m.groupValues[2])}"
        }
        return null
    }

    private fun extractData(text: String): String? {
        val m = dataRe.find(text) ?: unitDataRe.find(text) ?: return null
        return "${cleanNumber(m.groupValues[1])} ${normalizeDataUnit(m.groupValues[2])}"
    }

    private fun cleanNumber(s: String): String = s.replace('٬', ',')

    private fun normalizeCurrencyUnit(u: String): String = when (u.lowercase()) {
        "rial", "rials", "irr", "ریال" -> "IRR"
        "toman", "irt", "تومان", "تومن" -> "IRT"
        else -> u
    }

    private fun normalizeDataUnit(u: String): String = when (u.lowercase()) {
        "gb", "گیگابایت" -> "GB"
        "mb", "مگابایت" -> "MB"
        "kb", "کیلوبایت" -> "KB"
        else -> u.uppercase()
    }
}
