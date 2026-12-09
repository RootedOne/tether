import Foundation

/// Supported Iranian mobile operators for USSD quick actions and response parsing.
public enum IranCarrier: String, CaseIterable, Codable, Hashable, Sendable {
    case mci
    case irancell
    case rightel

    public static func detect(from carrierName: String) -> IranCarrier? {
        let folded = SearchText.fold(carrierName).lowercased()
        if folded.contains("mci") || folded.contains("hamrah") || folded.contains("همراه اول") || folded.contains("43211") {
            return .mci
        }
        if folded.contains("irancell") || folded.contains("mtn") || folded.contains("ایرانسل") || folded.contains("43235") {
            return .irancell
        }
        if folded.contains("rightel") || folded.contains("رایتل") || folded.contains("43220") {
            return .rightel
        }
        return nil
    }

    public static func detect(from carriers: [String]) -> IranCarrier? {
        for name in carriers {
            if let hit = detect(from: name) { return hit }
        }
        return nil
    }
}

public enum UssdPresetKind: String, CaseIterable, Codable, Hashable, Sendable {
    case balance
    case internet
    case recharge
}

public struct UssdPreset: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let carrier: IranCarrier
    public let kind: UssdPresetKind
    public let code: String
    public let titleKey: String

    public init(id: String, carrier: IranCarrier, kind: UssdPresetKind, code: String, titleKey: String) {
        self.id = id
        self.carrier = carrier
        self.kind = kind
        self.code = code
        self.titleKey = titleKey
    }

    public static func presets(for carrier: IranCarrier) -> [UssdPreset] {
        switch carrier {
        case .mci:
            return [
                UssdPreset(id: "mci-bal", carrier: .mci, kind: .balance, code: "*140*11#", titleKey: "Balance"),
                UssdPreset(id: "mci-net", carrier: .mci, kind: .internet, code: "*100*0#", titleKey: "Remaining internet"),
                UssdPreset(id: "mci-chg", carrier: .mci, kind: .recharge, code: "*10#", titleKey: "Recharge & packages"),
            ]
        case .irancell:
            return [
                UssdPreset(id: "mtn-bal", carrier: .irancell, kind: .balance, code: "*141*1#", titleKey: "Balance"),
                UssdPreset(id: "mtn-net", carrier: .irancell, kind: .internet, code: "*555*1*4#", titleKey: "Remaining internet"),
                UssdPreset(id: "mtn-chg", carrier: .irancell, kind: .recharge, code: "*555#", titleKey: "Recharge & packages"),
            ]
        case .rightel:
            return [
                UssdPreset(id: "rgt-bal", carrier: .rightel, kind: .balance, code: "*140#", titleKey: "Balance"),
                UssdPreset(id: "rgt-net", carrier: .rightel, kind: .internet, code: "*144#", titleKey: "Remaining internet"),
                UssdPreset(id: "rgt-chg", carrier: .rightel, kind: .recharge, code: "*142#", titleKey: "Recharge & packages"),
            ]
        }
    }
}

public struct UssdSummary: Equatable, Sendable {
    public struct Item: Identifiable, Equatable, Sendable {
        public let id: String
        public let labelKey: String
        public let value: String
        public let isLtrValue: Bool

        public init(id: String, labelKey: String, value: String, isLtrValue: Bool = true) {
            self.id = id
            self.labelKey = labelKey
            self.value = value
            self.isLtrValue = isLtrValue
        }
    }

    public let carrier: IranCarrier?
    public let items: [Item]
    public let raw: String

    public init(carrier: IranCarrier?, items: [Item], raw: String) {
        self.carrier = carrier
        self.items = items
        self.raw = raw
    }
}

/// Parses common MCI, Irancell, and Rightel Persian/English USSD outputs into clean summary cards.
public enum IranUssdParser {
    private static let amountRe = try! NSRegularExpression(
        pattern: "(?:اعتبار|موجودی|مانده|شارژ|balance|credit|remaining balance)[^\\d\\n]{0,24}([\\d,٬\\.]+)\\s*(ریال|تومان|تومن|rial|rials|toman|irr|irt)?",
        options: [.caseInsensitive]
    )
    private static let unitFirstAmountRe = try! NSRegularExpression(
        pattern: "([\\d,٬\\.]+)\\s*(ریال|تومان|تومن|rials?|toman|irr|irt)",
        options: [.caseInsensitive]
    )
    private static let dataRe = try! NSRegularExpression(
        pattern: "(?:اینترنت|حجم|بسته|باقیمانده|باقی\\s*مانده|data|internet|remaining|volume)[^\\d\\n]{0,28}([\\d,٬\\.]+)\\s*(گیگابایت|مگابایت|کیلوبایت|gb|mb|kb)",
        options: [.caseInsensitive]
    )
    private static let unitDataRe = try! NSRegularExpression(
        pattern: "([\\d,٬\\.]+)\\s*(گیگابایت|مگابایت|gb|mb)",
        options: [.caseInsensitive]
    )
    private static let expiryRe = try! NSRegularExpression(
        pattern: "(?:اعتبار تا|تا تاریخ|انقضا|پایان|valid(?:\\s+until)?|exp(?:iry)?)[^\\d\\n]{0,20}(\\d{2,4}[/-]\\d{1,2}[/-]\\d{1,4}|\\d+\\s*(?:روز|days?))",
        options: [.caseInsensitive]
    )

    public static func parse(_ raw: String, carrier: IranCarrier? = nil) -> UssdSummary? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let normalized = OTPExtractor.normalizeDigits(trimmed)
        let detected = carrier ?? IranCarrier.detect(from: normalized)
        var items: [UssdSummary.Item] = []

        if let bal = extractBalance(normalized) {
            items.append(UssdSummary.Item(id: "balance", labelKey: "Balance", value: bal, isLtrValue: true))
        }
        if let data = extractData(normalized) {
            items.append(UssdSummary.Item(id: "data", labelKey: "Remaining internet", value: data, isLtrValue: true))
        }
        if let exp = firstMatch(expiryRe, in: normalized, group: 1) {
            items.append(UssdSummary.Item(id: "expiry", labelKey: "Validity", value: exp.trimmingCharacters(in: .whitespaces), isLtrValue: true))
        }

        guard !items.isEmpty else { return nil }
        return UssdSummary(carrier: detected, items: items, raw: trimmed)
    }

    private static func extractBalance(_ text: String) -> String? {
        let ns = text as NSString
        let range = NSRange(location: 0, length: ns.length)
        if let m = amountRe.firstMatch(in: text, range: range) {
            let num = cleanNumber(ns.substring(with: m.range(at: 1)))
            guard !num.isEmpty else { return nil }
            if m.range(at: 2).location != NSNotFound {
                let unit = ns.substring(with: m.range(at: 2))
                return "\(num) \(normalizeCurrencyUnit(unit))"
            }
            // Fallback unit check inside the whole line if omitted directly after digits
            if let um = unitFirstAmountRe.firstMatch(in: text, range: range),
               um.range(at: 2).location != NSNotFound {
                return "\(num) \(normalizeCurrencyUnit(ns.substring(with: um.range(at: 2))))"
            }
            return num
        }
        if let m = unitFirstAmountRe.firstMatch(in: text, range: range) {
            let num = cleanNumber(ns.substring(with: m.range(at: 1)))
            let unit = normalizeCurrencyUnit(ns.substring(with: m.range(at: 2)))
            return "\(num) \(unit)"
        }
        return nil
    }

    private static func extractData(_ text: String) -> String? {
        let ns = text as NSString
        let range = NSRange(location: 0, length: ns.length)
        let match = dataRe.firstMatch(in: text, range: range) ?? unitDataRe.firstMatch(in: text, range: range)
        guard let m = match else { return nil }
        let num = cleanNumber(ns.substring(with: m.range(at: 1)))
        let unit = normalizeDataUnit(ns.substring(with: m.range(at: 2)))
        return "\(num) \(unit)"
    }

    private static func firstMatch(_ re: NSRegularExpression, in text: String, group: Int) -> String? {
        let ns = text as NSString
        guard let m = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              m.range(at: group).location != NSNotFound else { return nil }
        return ns.substring(with: m.range(at: group))
    }

    private static func cleanNumber(_ s: String) -> String {
        s.replacingOccurrences(of: "٬", with: ",")
    }

    private static func normalizeCurrencyUnit(_ u: String) -> String {
        switch u.lowercased() {
        case "rial", "rials", "irr", "ریال": return "IRR"
        case "toman", "irt", "تومان", "تومن": return "IRT"
        default: return u
        }
    }

    private static func normalizeDataUnit(_ u: String) -> String {
        switch u.lowercased() {
        case "gb", "گیگابایت": return "GB"
        case "mb", "مگابایت": return "MB"
        case "kb", "کیلوبایت": return "KB"
        default: return u.uppercased()
        }
    }
}
