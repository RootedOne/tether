import Foundation

/// Zero-allocation ASCII/UTF-8 slicing and matching helpers (iOS 12–27).
private enum HostTextFast {
    private static let wsAndNewlines = CharacterSet.whitespacesAndNewlines

    @inline(__always)
    static func normalizeNewlines(_ raw: String) -> String {
        guard raw.utf8.contains(0x0D) else { return raw }
        return raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    @inline(__always)
    private static func isASCIIWhitespace(_ b: UInt8) -> Bool {
        b == 0x20 || (b >= 0x09 && b <= 0x0D)
    }

    /// Zero-copy whitespace trim for ASCII boundaries, falling back to Unicode `CharacterSet.whitespacesAndNewlines` only if a boundary byte >= 0x80.
    static func trimWhitespace(_ s: Substring) -> Substring {
        let utf8 = s.utf8
        var start = utf8.startIndex
        var end = utf8.endIndex

        while start < end {
            let b = utf8[start]
            if b < 0x80 {
                if isASCIIWhitespace(b) {
                    start = utf8.index(after: start)
                    continue
                }
                break
            } else {
                let scalarIdx = s.unicodeScalars.index(start, offsetBy: 0)
                if wsAndNewlines.contains(s.unicodeScalars[scalarIdx]) {
                    start = s.unicodeScalars.index(after: scalarIdx)
                    continue
                }
                break
            }
        }

        while end > start {
            let prev = utf8.index(before: end)
            let b = utf8[prev]
            if b < 0x80 {
                if isASCIIWhitespace(b) {
                    end = prev
                    continue
                }
                break
            } else {
                let scalarPrev = s.unicodeScalars.index(before: end)
                if wsAndNewlines.contains(s.unicodeScalars[scalarPrev]) {
                    end = scalarPrev
                    continue
                }
                break
            }
        }

        return s[start..<end]
    }

    @inline(__always)
    static func hasCaseInsensitiveASCIIPrefix(_ s: Substring, _ lowerASCII: [UInt8]) -> Bool {
        let utf8 = s.utf8
        guard utf8.count >= lowerASCII.count else { return false }
        var idx = utf8.startIndex
        for target in lowerASCII {
            let b = utf8[idx]
            let folded = (b >= 0x41 && b <= 0x5A) ? (b | 0x20) : b
            if folded != target { return false }
            idx = utf8.index(after: idx)
        }
        return true
    }

    @inline(__always)
    static func equalsCaseInsensitiveASCII(_ s: Substring, _ lowerASCII: [UInt8]) -> Bool {
        let utf8 = s.utf8
        guard utf8.count == lowerASCII.count else { return false }
        var idx = utf8.startIndex
        for target in lowerASCII {
            let b = utf8[idx]
            let folded = (b >= 0x41 && b <= 0x5A) ? (b | 0x20) : b
            if folded != target { return false }
            idx = utf8.index(after: idx)
        }
        return true
    }

    @inline(__always)
    static func equalsExactASCII(_ s: Substring, _ exactASCII: [UInt8]) -> Bool {
        let utf8 = s.utf8
        guard utf8.count == exactASCII.count else { return false }
        var idx = utf8.startIndex
        for target in exactASCII {
            if utf8[idx] != target { return false }
            idx = utf8.index(after: idx)
        }
        return true
    }
}

/// Outbound `TetherSend` Shortcut envelope (iOS 12–27, UTF-8 / Persian / multiline / emoji safe).
public struct HostOutboundEnvelope: Equatable {
    public static let marker = "TETHER_OUTBOUND_V1"
    public static let shortcutName = "TetherSend"

    private static let markerBytes = Array("TETHER_OUTBOUND_V1".utf8)
    private static let defaultShortcutURL = URL(string: "shortcuts://run-shortcut?name=TetherSend&input=clipboard")

    public var to: String
    public var body: String

    public init(to: String, body: String) {
        self.to = to
        self.body = body
    }

    /// Encodes as `TETHER_OUTBOUND_V1\n<to>\n<body>`.
    public func encoded() -> String {
        "\(Self.marker)\n\(to)\n\(body)"
    }

    public static func parse(_ text: String) -> HostOutboundEnvelope? {
        let normalized = HostTextFast.normalizeNewlines(text)
        let utf8 = normalized.utf8
        guard let nl1 = utf8.firstIndex(of: 0x0A) else { return nil }
        let line1 = HostTextFast.trimWhitespace(normalized[..<nl1])
        guard HostTextFast.equalsExactASCII(line1, markerBytes) else { return nil }

        let afterNl1 = utf8.index(after: nl1)
        guard let nl2 = utf8[afterNl1...].firstIndex(of: 0x0A) else { return nil }
        let recipientSub = HostTextFast.trimWhitespace(normalized[afterNl1..<nl2])
        guard !recipientSub.isEmpty else { return nil }

        let afterNl2 = utf8.index(after: nl2)
        let bodySub = normalized[afterNl2...]
        guard !HostTextFast.trimWhitespace(bodySub).isEmpty else { return nil }

        return HostOutboundEnvelope(to: String(recipientSub), body: String(bodySub))
    }

    /// Primary Shortcut runner URL reading the outbound envelope from clipboard.
    public static func shortcutURL(name: String = shortcutName) -> URL? {
        if name == shortcutName {
            return defaultShortcutURL
        }
        var comps = URLComponents()
        comps.scheme = "shortcuts"
        comps.host = "run-shortcut"
        comps.queryItems = [
            URLQueryItem(name: "name", value: name),
            URLQueryItem(name: "input", value: "clipboard")
        ]
        return comps.url
    }

    /// Optional URL-encoded text fallback runner URL.
    public func shortcutTextURL(name: String = shortcutName) -> URL? {
        var comps = URLComponents()
        comps.scheme = "shortcuts"
        comps.host = "run-shortcut"
        comps.queryItems = [
            URLQueryItem(name: "name", value: name),
            URLQueryItem(name: "input", value: "text"),
            URLQueryItem(name: "text", value: encoded())
        ]
        return comps.url
    }
}

/// Parsed `tetherhost://resume?status=sent[&id=<msgId>]` callback from `TetherSend`.
public struct HostResumeEvent: Equatable {
    public enum Status: String, Equatable {
        case sent
        case cancelled
        case failed
    }

    public var status: Status
    public var id: String?

    public init(status: Status, id: String? = nil) {
        self.status = status
        self.id = id
    }

    public static func parse(_ url: URL) -> HostResumeEvent? {
        guard url.scheme?.lowercased() == "tetherhost" else { return nil }
        let host = url.host?.lowercased() ?? ""
        let path = url.path.lowercased()
        guard host == "resume" || path == "/resume" || path == "resume" else { return nil }
        guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        var map: [String: String] = [:]
        for item in comps.queryItems ?? [] {
            if let v = item.value { map[item.name.lowercased()] = v }
        }
        let rawStatus = (map["status"] ?? "sent").lowercased()
        let status: Status
        switch rawStatus {
        case "sent", "ok", "success": status = .sent
        case "cancelled", "canceled": status = .cancelled
        case "failed", "error": status = .failed
        default: return nil
        }
        let msgId = map["id"].flatMap { $0.isEmpty ? nil : $0 }
        return HostResumeEvent(status: status, id: msgId)
    }

    public static let resumeURLTemplate = "tetherhost://resume?status=sent"
    public static let ingestClipboardURLTemplate = "tetherhost://ingest-clipboard"
}

/// Sender-preserving inbound clipboard parser supporting Format A1 (`TETHER_INBOUND_V1`),
/// Format A2 (implicit phone/email/`From:`/`Sender:` header), Format B (JSON), and Format C (raw manual copy).
public enum HostClipboardParser {
    public static let inboundMarker = "TETHER_INBOUND_V1"

    private static let inboundMarkerBytes = Array("TETHER_INBOUND_V1".utf8)
    private static let outboundMarkerBytes = Array("TETHER_OUTBOUND_V1".utf8)
    private static let prefixIMsgBracket = Array("[imessage]".utf8)
    private static let prefixIMsgBracketSp = Array("[imessage] ".utf8)
    private static let prefixFromColon = Array("from:".utf8)
    private static let prefixSenderColon = Array("sender:".utf8)
    private static let flagIMsg1 = Array("imessage=1".utf8)
    private static let flagIMsgTrue = Array("imessage=true".utf8)
    private static let flagIsIMsgTrue = Array("isimessage=true".utf8)

    public static func parse(_ raw: String,
                             fallbackSender: String = "Clipboard",
                             nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) -> (payload: HostIngestPayload, hasMarker: Bool)? {
        let normalized = HostTextFast.normalizeNewlines(raw)
        let trimmedAll = HostTextFast.trimWhitespace(normalized[...])
        guard !trimmedAll.isEmpty else { return nil }

        let utf8 = normalized.utf8
        let nl1 = utf8.firstIndex(of: 0x0A)
        let line1Raw = nl1.map { normalized[..<$0] } ?? normalized[...]
        let firstTrimmed = HostTextFast.trimWhitespace(line1Raw)

        // Never self-ingest our own outbound TetherSend envelope.
        if HostTextFast.equalsExactASCII(firstTrimmed, outboundMarkerBytes) {
            return nil
        }

        // Format A1: Wizard Recommended Marker (`TETHER_INBOUND_V1\n<sender>\n<body>`)
        if HostTextFast.equalsExactASCII(firstTrimmed, inboundMarkerBytes) {
            guard let nl1 = nl1 else { return nil }
            let afterNl1 = utf8.index(after: nl1)
            guard let nl2 = utf8[afterNl1...].firstIndex(of: 0x0A) else { return nil }

            var senderSub = HostTextFast.trimWhitespace(normalized[afterNl1..<nl2])
            var isIMessage = false
            if HostTextFast.hasCaseInsensitiveASCIIPrefix(senderSub, prefixIMsgBracket) {
                isIMessage = true
                senderSub = HostTextFast.trimWhitespace(senderSub.dropFirst(prefixIMsgBracket.count))
            }

            let afterNl2 = utf8.index(after: nl2)
            var bodySub = normalized[afterNl2...]

            // Check optional `imessage=1` / `imessage=true` / `isimessage=true` metadata line
            if let nl3 = utf8[afterNl2...].firstIndex(of: 0x0A) {
                let firstBodyTrimmed = HostTextFast.trimWhitespace(normalized[afterNl2..<nl3])
                if HostTextFast.equalsCaseInsensitiveASCII(firstBodyTrimmed, flagIMsg1) ||
                   HostTextFast.equalsCaseInsensitiveASCII(firstBodyTrimmed, flagIMsgTrue) ||
                   HostTextFast.equalsCaseInsensitiveASCII(firstBodyTrimmed, flagIsIMsgTrue) {
                    isIMessage = true
                    bodySub = normalized[utf8.index(after: nl3)...]
                }
            }

            if HostTextFast.hasCaseInsensitiveASCIIPrefix(bodySub, prefixIMsgBracketSp) {
                isIMessage = true
                bodySub = bodySub.dropFirst(prefixIMsgBracketSp.count)
            }

            guard !HostTextFast.trimWhitespace(bodySub).isEmpty else { return nil }
            if isLikelyEmail(senderSub) { isIMessage = true }
            let finalSender = senderSub.isEmpty ? fallbackSender : String(senderSub)
            let payload = HostIngestPayload(from: finalSender, body: String(bodySub), isIMessage: isIMessage, timestampMs: nowMs)
            return (payload, true)
        }

        // Format B: JSON (`{"sender":"...","body":"...","isIMessage":true}`)
        if trimmedAll.utf8.first == 0x7B && trimmedAll.utf8.last == 0x7D,
           let obj = (try? JSONSerialization.jsonObject(with: Data(trimmedAll.utf8))) as? [String: Any] {
            let body = (obj["body"] as? String) ?? (obj["text"] as? String) ?? ""
            if !HostTextFast.trimWhitespace(body[...]).isEmpty {
                let rawSenderStr = (obj["sender"] as? String) ?? (obj["from"] as? String) ?? ""
                let senderTrimmed = HostTextFast.trimWhitespace(rawSenderStr[...])
                let imsgBool: Bool
                if let b = obj["isIMessage"] as? Bool {
                    imsgBool = b
                } else if let b = obj["imessage"] as? Bool {
                    imsgBool = b
                } else if let n = obj["imessage"] as? Int {
                    imsgBool = (n != 0)
                } else {
                    imsgBool = isLikelyEmail(senderTrimmed)
                }
                let ts = (obj["ts"] as? NSNumber)?.int64Value ?? nowMs
                let sub = (obj["sub"] as? NSNumber)?.intValue
                let attach = obj["attachment"] as? String
                let finalSender = senderTrimmed.isEmpty ? fallbackSender : String(senderTrimmed)
                let payload = HostIngestPayload(from: finalSender, body: body, isIMessage: imsgBool,
                                                attachment: attach, timestampMs: ts, sub: sub)
                return (payload, true)
            }
        }

        // Format A2: Implicit Sender Header (multi-line with `From:`/`Sender:`, email, or phone number on line 1)
        if let nl1 = nl1 {
            let restSub = normalized[utf8.index(after: nl1)...]
            if !HostTextFast.trimWhitespace(restSub).isEmpty {
                if HostTextFast.hasCaseInsensitiveASCIIPrefix(firstTrimmed, prefixFromColon) {
                    let extracted = HostTextFast.trimWhitespace(firstTrimmed.dropFirst(prefixFromColon.count))
                    if !extracted.isEmpty {
                        let payload = HostIngestPayload(from: String(extracted), body: String(restSub),
                                                        isIMessage: isLikelyEmail(extracted), timestampMs: nowMs)
                        return (payload, false)
                    }
                } else if HostTextFast.hasCaseInsensitiveASCIIPrefix(firstTrimmed, prefixSenderColon) {
                    let extracted = HostTextFast.trimWhitespace(firstTrimmed.dropFirst(prefixSenderColon.count))
                    if !extracted.isEmpty {
                        let payload = HostIngestPayload(from: String(extracted), body: String(restSub),
                                                        isIMessage: isLikelyEmail(extracted), timestampMs: nowMs)
                        return (payload, false)
                    }
                } else if isLikelyEmail(firstTrimmed) {
                    let payload = HostIngestPayload(from: String(firstTrimmed), body: String(restSub),
                                                    isIMessage: true, timestampMs: nowMs)
                    return (payload, false)
                } else if isLikelyPhoneHeader(firstTrimmed) {
                    let payload = HostIngestPayload(from: String(firstTrimmed), body: String(restSub),
                                                    isIMessage: false, timestampMs: nowMs)
                    return (payload, false)
                }
            }
        }

        // Format C: Raw manual copy from Apple Messages (preserve verbatim)
        let payload = HostIngestPayload(from: fallbackSender, body: normalized, isIMessage: false, timestampMs: nowMs)
        return (payload, false)
    }

    @inline(__always)
    private static func isLikelyEmail(_ s: Substring) -> Bool {
        let utf8 = s.utf8
        guard !utf8.isEmpty else { return false }
        var atIdx: String.UTF8View.Index?
        var idx = utf8.startIndex
        while idx < utf8.endIndex {
            let b = utf8[idx]
            if b == 0x20 || b == 0x09 { return false }
            if b == 0x40 { // '@'
                if atIdx == nil { atIdx = idx }
            }
            idx = utf8.index(after: idx)
        }
        guard let at = atIdx, at > utf8.startIndex else { return false }
        let domStart = utf8.index(after: at)
        guard domStart < utf8.endIndex else { return false }
        if utf8[domStart] == 0x2E { return false }
        if utf8[utf8.index(before: utf8.endIndex)] == 0x2E { return false }
        return utf8[domStart...].contains(0x2E)
    }

    @inline(__always)
    private static func isLikelyPhoneHeader(_ s: Substring) -> Bool {
        let scalars = s.unicodeScalars
        guard !scalars.isEmpty else { return false }
        var digitCount = 0
        for scalar in scalars {
            let v = scalar.value
            if (v >= 0x30 && v <= 0x39) || (v >= 0x06F0 && v <= 0x06F9) || (v >= 0x0660 && v <= 0x0669) {
                digitCount += 1
            } else if v == 0x2B || v == 0x2D || v == 0x28 || v == 0x29 || v == 0x2E || v == 0x20 {
                continue
            } else {
                return false
            }
        }
        return digitCount >= 3
    }
}

/// Thread-safe 60-second FNV-1a 64-bit deduplicator with zero-allocation ASCII hashing and amortized pruning.
public final class HostIngestDeduplicator {
    public static let fnvOffsetBasis: UInt64 = 0xcbf29ce484222325
    public static let fnvPrime: UInt64 = 0x100000001b3

    public let windowSeconds: TimeInterval
    private let lock = NSLock()
    private var seen: [UInt64: TimeInterval] = [:]
    private var lastPruneTime: TimeInterval = -.infinity

    public init(windowSeconds: TimeInterval = 60.0) {
        self.windowSeconds = windowSeconds
    }

    public static func fnv1a64(sender: String, body: String) -> UInt64 {
        let trimmed = HostTextFast.trimWhitespace(sender[...])
        var hash = fnvOffsetBasis

        // Fast zero-allocation ASCII path; falls back to lowercased() only if sender contains non-ASCII Unicode
        var hasNonASCII = false
        for b in trimmed.utf8 {
            if b >= 0x80 {
                hasNonASCII = true
                break
            }
        }

        if !hasNonASCII {
            for b in trimmed.utf8 {
                let lower = (b >= 0x41 && b <= 0x5A) ? (b | 0x20) : b
                hash ^= UInt64(lower)
                hash = hash &* fnvPrime
            }
        } else {
            for b in String(trimmed).lowercased().utf8 {
                hash ^= UInt64(b)
                hash = hash &* fnvPrime
            }
        }

        // Mix NUL separator
        hash ^= 0
        hash = hash &* fnvPrime

        // Stream body UTF-8 directly
        for b in body.utf8 {
            hash ^= UInt64(b)
            hash = hash &* fnvPrime
        }
        return hash
    }

    public func shouldAccept(sender: String, body: String, now: Date = Date()) -> Bool {
        let key = Self.fnv1a64(sender: sender, body: body)
        let nowRef = now.timeIntervalSinceReferenceDate
        lock.lock(); defer { lock.unlock() }

        // Exact expiry check on lookup
        if let prev = seen[key], (nowRef - prev) < windowSeconds {
            return false
        }

        // Amortized dictionary sweep
        let pruneInterval = min(windowSeconds * 0.5, 10.0)
        if seen.count >= 64 && ((nowRef - lastPruneTime) >= pruneInterval || seen.count >= 1024) {
            let cutoff = nowRef - windowSeconds
            for (k, ts) in seen where ts <= cutoff {
                seen.removeValue(forKey: k)
            }
            lastPruneTime = nowRef
        }

        seen[key] = nowRef
        return true
    }

    public func reset() {
        lock.lock()
        seen.removeAll(keepingCapacity: false)
        lastPruneTime = -.infinity
        lock.unlock()
    }
}
