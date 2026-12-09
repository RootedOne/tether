import Testing
@testable import TetherCore

@Suite struct SmsClassifierTests {
    @Test func classifiesIranianAdsWithLaghw11AndPromos() {
        let a1 = SmsClassifier.analyze(sender: "9810001234", body: "تخفیف ۵۰٪ ویژه بهاره! همین الان خرید کنید. لغو۱۱")
        #expect(a1.category == .ads)
        #expect(a1.otpCode == nil)

        let a2 = SmsClassifier.analyze(sender: "50004000", body: "جشنواره بزرگ فروش اقساطی!\nلغو11")
        #expect(a2.category == .ads)

        let a3 = SmsClassifier.analyze(sender: "30001234", body: "فروش ویژه تا پایان هفته با پیشنهاد ویژه")
        #expect(a3.category == .ads)
    }

    @Test func classifiesIranianBanksAndOtpWithoutMisclassifyingShortcodesAsAds() {
        // Bank transaction coming from a 3000 shortcode MUST remain .banking, NOT .ads
        let tx = SmsClassifier.analyze(sender: "30008811", body: "بانک ملت\nبرداشت 2,500,000 ریال از حساب 1234\nمانده: 18,400,000 ریال")
        #expect(tx.category == .banking)
        #expect(tx.otpCode == nil)

        let blu = SmsClassifier.analyze(sender: "BluBank", body: "بلوبانک: واریز ۵۰۰,۰۰۰ تومان به حساب شما")
        #expect(blu.category == .banking)

        let otp = SmsClassifier.analyze(sender: "SAMANBANK", body: "بانک سامان\nرمز پویا: ۴۹۲۰۱۱\nمبلغ: ۱,۲۰۰,۰۰۰ ریال")
        #expect(otp.category == .otp)
        #expect(otp.otpCode == "492011")

        let otpEn = SmsClassifier.analyze(sender: "Mellat", body: "Your OTP code: 817263")
        #expect(otpEn.category == .otp)
        #expect(otpEn.otpCode == "817263")
    }

    @Test func classifiesRegularHumanMessagesAsPersonalAndHashesDeterministically() {
        let p = SmsClassifier.analyze(sender: "+10000000001", body: "سلام، ساعت ۷ میبینمت")
        #expect(p.category == .personal)
        #expect(p.otpCode == nil)
        #expect(p.bodyHash == SmsClassifier.hashBody("سلام، ساعت ۷ میبینمت"))
        #expect(p.bodyHash != SmsClassifier.hashBody("سلام، ساعت ۸ میبینمت"))
    }
}
