import Foundation

/// Auto-categorization buckets for SMS inbox filtering and notification muting.
public enum SmsCategory: String, CaseIterable, Codable, Hashable, Sendable {
    case all
    case personal
    case banking
    case otp
    case ads
}

/// Cached classification + OTP extraction result for one SMS message.
public struct SmsAnalysis: Codable, Equatable, Hashable, Sendable {
    public var category: SmsCategory
    public var otpCode: String?
    public var bodyHash: UInt64

    public init(category: SmsCategory, otpCode: String?, bodyHash: UInt64) {
        self.category = category
        self.otpCode = otpCode
        self.bodyHash = bodyHash
    }
}

/// Pure, off-main-actor-safe Iranian + general SMS classifier and FNV-1a body hasher.
public enum SmsClassifier {
    private static let adPhrases = [
        "لغو۱۱", "لغو ۱۱", "لغو11", "لغو 11", "لغو=11", "لغو:11", "لغو=۱۱", "لغو:۱۱",
        "ارسال عدد 11", "ارسال عدد ۱۱", "لغو ارسال", "لغو پیامک",
    ]
    private static let adKeywords = [
        "تخفیف", "جشنواره", "قرعه کشی", "قرعه‌کشی", "پیشنهاد ویژه", "فروش ویژه",
        "خرید اقساطی", "کد تخفیف", "تبلیغ", "جایزه", "قرعه", "حراج",
    ]
    private static let promoShortcodePrefixes = [
        "1000", "2000", "3000", "5000", "9000",
        "981000", "982000", "983000", "985000", "989000",
    ]

    private static let bankNames = [
        "بانک", "بانك", "ملی", "ملت", "صادرات", "سامان", "پاسارگاد", "تجارت", "سپه",
        "کشاورزی", "مسکن", "رفاه", "شهر", "اقتصاد نوین", "پارسیان", "سینا", "آینده",
        "کارآفرین", "کارافرین", "رسالت", "بلوبانک", "بلو بانک", "بلو", "ویپاد", "دی",
        "پست بانک", "گردشگری", "ایران زمین", "شاپرک", "شبا",
        "melli", "mellat", "saman", "pasargad", "tejarat", "saderat", "sepah", "parsian", "blubank", "bank",
    ]
    private static let transactionMarkers = [
        "واریز", "برداشت", "مانده", "موجودی", "انتقال وجه", "کارت به کارت",
        "خرید اینترنتی", "پرداخت قبض", "تراکنش", "حساب", "شماره کارت",
        "ریال", "تومان", "تومن", "irr", "irt",
    ]

    /// Deterministic FNV-1a 64-bit hash so cached analysis survives process launches cleanly.
    public static func hashBody(_ body: String) -> UInt64 {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in body.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x100000001b3
        }
        return hash
    }

    public static func analyze(sender: String, body: String) -> SmsAnalysis {
        let normalized = OTPExtractor.normalizeDigits(body)
        let folded = SearchText.fold(normalized).lowercased()
        let senderClean = OTPExtractor.normalizeDigits(sender)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "+", with: "")

        let otp = OTPExtractor.extract(body)
        let hasBank = containsAny(folded, bankNames)
        let hasTx = containsAny(folded, transactionMarkers)
        let hasAdUnsubscribe = containsAny(folded, adPhrases)
        let hasPromoCue = containsAny(folded, adKeywords)
        let isShortcode = promoShortcodePrefixes.contains { senderClean.hasPrefix($0) }

        let category: SmsCategory
        if hasAdUnsubscribe {
            // Explicit Iranian carrier unsubscribe marker `لغو11` / `لغو۱۱` marks commercial spam,
            // unless it carries a verified bank OTP word without promo copy.
            category = (otp != nil && !hasPromoCue) ? .otp : .ads
        } else if isShortcode && hasPromoCue && !hasTx && otp == nil {
            category = .ads
        } else if otp != nil {
            category = .otp
        } else if (hasBank && hasTx) || (hasTx && (containsAmountUnit(folded) || containsCardOrAccount(folded))) || hasStrongBankTx(folded) {
            category = .banking
        } else {
            category = .personal
        }

        return SmsAnalysis(category: category, otpCode: otp, bodyHash: hashBody(body))
    }

    public static func classify(sender: String, body: String) -> SmsCategory {
        analyze(sender: sender, body: body).category
    }

    private static func containsAny(_ text: String, _ terms: [String]) -> Bool {
        terms.contains { term in
            let ft = SearchText.fold(term).lowercased()
            return text.contains(ft)
        }
    }

    private static func containsAmountUnit(_ text: String) -> Bool {
        text.contains("ریال") || text.contains("تومان") || text.contains("تومن") || text.contains("irr") || text.contains("irt")
    }

    private static func containsCardOrAccount(_ text: String) -> Bool {
        text.contains("کارت") || text.contains("حساب") || text.contains("شبا") || text.contains("مانده") || text.contains("موجودی")
    }

    private static func hasStrongBankTx(_ text: String) -> Bool {
        (text.contains("واریز") || text.contains("برداشت")) && (text.contains("مانده") || text.contains("موجودی") || text.contains("بانک"))
    }
}
