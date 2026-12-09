import Testing
@testable import TetherCore

@Suite struct IranUssdTests {
    @Test func detectsIranianCarriersFromSimNames() {
        #expect(IranCarrier.detect(from: "IR-MCI") == .mci)
        #expect(IranCarrier.detect(from: "همراه اول") == .mci)
        #expect(IranCarrier.detect(from: "Irancell") == .irancell)
        #expect(IranCarrier.detect(from: "MTN Irancell") == .irancell)
        #expect(IranCarrier.detect(from: "RighTel") == .rightel)
        #expect(IranCarrier.detect(from: "رایتل") == .rightel)
        #expect(IranCarrier.detect(from: "Unknown Carrier") == nil)
        #expect(UssdPreset.presets(for: .mci).map(\.code) == ["*140*11#", "*100*0#", "*10#"])
        #expect(UssdPreset.presets(for: .irancell).map(\.code) == ["*141*1#", "*555*1*4#", "*555#"])
        #expect(UssdPreset.presets(for: .rightel).map(\.code) == ["*140#", "*144#", "*142#"])
    }

    @Test func parsesMciIrancellAndRightelResponsesInPersianAndEnglish() {
        let mciFa = "مشترک گرامی همراه اول، اعتبار فعلی شما: ۱۲۵,۰۰۰ ریال\nباقیمانده بسته اینترنت: ۴.۵ گیگابایت\nاعتبار تا 1404/12/29"
        let s1 = IranUssdParser.parse(mciFa, carrier: .mci)!
        #expect(s1.carrier == .mci)
        #expect(s1.items.first { $0.id == "balance" }?.value == "125,000 IRR")
        #expect(s1.items.first { $0.id == "data" }?.value == "4.5 GB")
        #expect(s1.items.first { $0.id == "expiry" }?.value == "1404/12/29")

        let mtnEn = "MTN Irancell: Remaining balance is 45,200 Rial. Internet remaining: 850 MB valid until 15 days"
        let s2 = IranUssdParser.parse(mtnEn)!
        #expect(s2.carrier == .irancell)
        #expect(s2.items.first { $0.id == "balance" }?.value == "45,200 IRR")
        #expect(s2.items.first { $0.id == "data" }?.value == "850 MB")
        #expect(s2.items.first { $0.id == "expiry" }?.value == "15 days")

        let rgtFa = "رایتل: موجودی حساب ۵۲,۰۰۰ تومان\nحجم باقیمانده بسته: ۲.۲ گیگابایت"
        let s3 = IranUssdParser.parse(rgtFa)!
        #expect(s3.carrier == .rightel)
        #expect(s3.items.first { $0.id == "balance" }?.value == "52,000 IRT")
        #expect(s3.items.first { $0.id == "data" }?.value == "2.2 GB")

        #expect(IranUssdParser.parse("Welcome to carrier menu:\n1. Offers\n2. Exit") == nil)
    }
}
