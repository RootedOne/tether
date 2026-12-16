package app.tether.client.model

import app.tether.core.OtpExtractor
import app.tether.core.Sms

/** The one-time code of an incoming text, or null (the Copy code button and notification action). */
internal fun Sms.verificationCode(): String? = if (incoming) OtpExtractor.extract(body) else null

/** Delegates to [OtpExtractor] in `tether-core`, kept in sync with `OTPExtractor` and `protocol/vectors.json` › `otp`. */
internal object VerificationCode {
    fun extract(body: String): String? = OtpExtractor.extract(body)
}
