import Foundation
import Security

/// Parsed `tetherhost://ingest?...` payload from Apple Shortcuts or Share Extension.
public struct HostIngestPayload: Equatable {
    public var from: String
    public var to: String?
    public var body: String
    public var isIMessage: Bool
    public var attachment: String?
    public var timestampMs: Int64
    public var sub: Int?

    public init(from: String, to: String? = nil, body: String, isIMessage: Bool = false,
                attachment: String? = nil, timestampMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
                sub: Int? = nil) {
        self.from = from
        self.to = to
        self.body = body
        self.isIMessage = isIMessage
        self.attachment = attachment
        self.timestampMs = timestampMs
        self.sub = sub
    }
}

public enum HostIngestURLParser {
    public static func parse(_ url: URL) -> HostIngestPayload? {
        guard url.scheme?.lowercased() == "tetherhost" else { return nil }
        let host = url.host?.lowercased() ?? ""
        guard host == "ingest" || url.path.lowercased().contains("ingest") else { return nil }
        guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = comps.queryItems else { return nil }

        var map: [String: String] = [:]
        for item in items {
            if let v = item.value { map[item.name.lowercased()] = v }
        }

        let body = map["body"] ?? map["text"] ?? ""
        let from = map["from"] ?? map["addr"] ?? map["sender"] ?? ""
        guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }

        let imsgVal = map["imessage"]?.lowercased() ?? "0"
        let isIMsg = (imsgVal == "1" || imsgVal == "true" || imsgVal == "yes")
        let ts = map["ts"].flatMap(Int64.init) ?? Int64(Date().timeIntervalSince1970 * 1000)
        let sub = map["sub"].flatMap(Int.init)
        let sender = from.isEmpty ? (isIMsg ? "iMessage" : "Shortcut") : from
        return HostIngestPayload(from: sender, to: map["to"], body: body,
                                 isIMessage: isIMsg, attachment: map["attachment"],
                                 timestampMs: ts, sub: sub)
    }

    public static func templateURLString() -> String {
        "tetherhost://ingest?from=SENDER&body=TEXT&imessage=0"
    }
}

/// Encrypted at-rest store for TetherHost (AES-256-GCM via HostCrypto + Keychain 32-byte key, iOS 12–27).
public final class HostStore {
    public struct Snapshot: Codable, Equatable {
        public var nextSmsId: Int64 = 1
        public var nextCallId: Int64 = 1
        public var nextThreadId: Int64 = 1
        public var contactsVersion: Int = 1
        public var sms: [HostSms] = []
        public var calls: [HostCallEntry] = []
        public var contacts: [HostContact] = []
        public var scheduled: [HostSmsScheduled.Item] = []
        public var blocked: [String] = []
        public var muted: [Int64] = []
        public var threadByKey: [String: Int64] = [:]
        public var simProfiles: [Int: SimEnumerator.UserSimProfile] = [:]
    }

    private let lock = NSLock()
    private let fileURL: URL
    private let keyTag: String
    private var snapshot: Snapshot
    private var cachedMasterKey: Data?

    public init(fileURL: URL? = nil, keyTag: String = "app.tether.host.store.key") {
        self.keyTag = keyTag
        if let url = fileURL {
            self.fileURL = url
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory())
            let dir = base.appendingPathComponent("TetherHost", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            self.fileURL = dir.appendingPathComponent("store.enc")
        }
        self.snapshot = Snapshot()
        self.load()
    }

    private func masterKey() -> Data {
        if let cached = cachedMasterKey { return cached }
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrAccount: keyTag,
            kSecAttrService: "app.tether.host",
            kSecReturnData: true
        ]
        var result: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
           let d = result as? Data, d.count == 32 {
            cachedMasterKey = d
            return d
        }
        let fresh = hostRandomBytes(32)
        let add: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrAccount: keyTag,
            kSecAttrService: "app.tether.host",
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData: fresh
        ]
        SecItemDelete(query as CFDictionary)
        SecItemAdd(add as CFDictionary, nil)
        cachedMasterKey = fresh
        return fresh
    }

    private func saveLocked() {
        guard let plain = try? HostJSON.encode(snapshot) else { return }
        let nonce = hostRandomBytes(12)
        let aad = Data("tether-host-store-v1".utf8)
        guard let (ct, tag) = try? HostCrypto.aes256GCMSeal(key: masterKey(), nonce: nonce, plaintext: plain, aad: aad) else {
            return
        }
        var blob = Data(capacity: 12 + ct.count + 16)
        blob.append(nonce)
        blob.append(ct)
        blob.append(tag)
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? blob.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    public func load() {
        lock.lock(); defer { lock.unlock() }
        guard let blob = try? Data(contentsOf: fileURL), blob.count >= 12 + 16 else { return }
        let nonce = Data(blob.prefix(12))
        let ct = Data(blob.dropFirst(12).dropLast(16))
        let tag = Data(blob.suffix(16))
        let aad = Data("tether-host-store-v1".utf8)
        guard let plain = try? HostCrypto.aes256GCMOpen(key: masterKey(), nonce: nonce, ciphertext: ct, tag: tag, aad: aad),
              let decoded = try? JSONDecoder().decode(Snapshot.self, from: plain) else {
            return
        }
        self.snapshot = decoded
    }

    // MARK: - SMS

    @discardableResult
    public func ingestSms(addr: String, body: String, box: Int = 1, date: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
                          read: Bool = false, sub: Int? = nil) -> HostSms {
        lock.lock(); defer { lock.unlock() }
        let key = HostPhoneNumber.matchKey(addr).isEmpty ? addr.lowercased() : HostPhoneNumber.matchKey(addr)
        let thread: Int64
        if let existing = snapshot.threadByKey[key] {
            thread = existing
        } else {
            thread = snapshot.nextThreadId
            snapshot.nextThreadId += 1
            snapshot.threadByKey[key] = thread
        }
        let id = snapshot.nextSmsId
        snapshot.nextSmsId += 1
        let item = HostSms(id: id, thread: thread, addr: addr, body: body, date: date, box: box, read: read, sub: sub)
        snapshot.sms.append(item)
        saveLocked()
        return item
    }

    public func smsAfter(id lastId: Int64) -> [HostSms] {
        lock.lock(); defer { lock.unlock() }
        return snapshot.sms.filter { $0.id > lastId }.sorted { $0.id < $1.id }
    }

    public func allSmsCount() -> Int {
        lock.lock(); defer { lock.unlock() }
        return snapshot.sms.count
    }

    public func markRead(thread: Int64, upTo: Int64) -> [Int64] {
        lock.lock(); defer { lock.unlock() }
        for i in snapshot.sms.indices {
            if snapshot.sms[i].thread == thread && snapshot.sms[i].id <= upTo {
                snapshot.sms[i].read = true
            }
        }
        saveLocked()
        return unreadSmsIdsLocked()
    }

    public func unreadSmsIds() -> [Int64] {
        lock.lock(); defer { lock.unlock() }
        return unreadSmsIdsLocked()
    }

    private func unreadSmsIdsLocked() -> [Int64] {
        snapshot.sms.filter { $0.box == 1 && !$0.read }.map { $0.id }
    }

    public func deleteSms(ids: [Int64]?, thread: Int64?) -> [Int64] {
        lock.lock(); defer { lock.unlock() }
        var removed: [Int64] = []
        let idSet = Set(ids ?? [])
        snapshot.sms.removeAll { item in
            let match = (thread != nil && item.thread == thread) || idSet.contains(item.id)
            if match { removed.append(item.id) }
            return match
        }
        if let t = thread {
            snapshot.muted.removeAll { $0 == t }
        }
        saveLocked()
        return removed
    }

    // MARK: - Scheduled SMS

    public func scheduleSms(_ req: HostSmsSchedule, now: Date = Date()) -> HostSmsScheduled {
        lock.lock(); defer { lock.unlock() }
        let existingIdx = snapshot.scheduled.firstIndex(where: { $0.id == req.id })
        let targetDate = Date(timeIntervalSince1970: TimeInterval(req.at) / 1000.0)
        if let problem = HostScheduleValidator.validate(id: req.id, to: req.to, body: req.body,
                                                        at: targetDate, now: now,
                                                        pendingCount: snapshot.scheduled.count,
                                                        isReplacement: existingIdx != nil) {
            return HostSmsScheduled(items: snapshot.scheduled.sorted { $0.at < $1.at }, err: "\(problem)")
        }
        let item = HostSmsScheduled.Item(id: req.id, to: req.to, body: req.body, at: req.at, sub: req.sub)
        if let idx = existingIdx {
            snapshot.scheduled[idx] = item
        } else {
            snapshot.scheduled.append(item)
        }
        saveLocked()
        return HostSmsScheduled(items: snapshot.scheduled.sorted { $0.at < $1.at })
    }

    public func unscheduleSms(id: String) -> HostSmsScheduled {
        lock.lock(); defer { lock.unlock() }
        snapshot.scheduled.removeAll { $0.id == id }
        saveLocked()
        return HostSmsScheduled(items: snapshot.scheduled.sorted { $0.at < $1.at })
    }

    public func scheduledSms() -> [HostSmsScheduled.Item] {
        lock.lock(); defer { lock.unlock() }
        return snapshot.scheduled.sorted { $0.at < $1.at }
    }

    // MARK: - Calls

    @discardableResult
    public func appendCall(num: String, name: String? = nil, dur: Int = 0, type: Int = 2,
                           date: Int64 = Int64(Date().timeIntervalSince1970 * 1000), sub: Int? = nil) -> HostCallEntry {
        lock.lock(); defer { lock.unlock() }
        let id = snapshot.nextCallId
        snapshot.nextCallId += 1
        let entry = HostCallEntry(id: id, num: num, name: name, date: date, dur: dur, type: type, sub: sub)
        snapshot.calls.append(entry)
        saveLocked()
        return entry
    }

    public func callsAfter(id lastId: Int64) -> [HostCallEntry] {
        lock.lock(); defer { lock.unlock() }
        return snapshot.calls.filter { $0.id > lastId }.sorted { $0.id < $1.id }
    }

    public func deleteCalls(ids: [Int64]?, all: Bool?) -> [Int64] {
        lock.lock(); defer { lock.unlock() }
        if all == true {
            let removed = snapshot.calls.map { $0.id }
            snapshot.calls.removeAll()
            saveLocked()
            return removed
        }
        let idSet = Set(ids ?? [])
        var removed: [Int64] = []
        snapshot.calls.removeAll { item in
            let m = idSet.contains(item.id)
            if m { removed.append(item.id) }
            return m
        }
        saveLocked()
        return removed
    }

    // MARK: - Lists & Sync IDs

    public func updateList(_ req: HostListsSet) -> HostBlockLists {
        lock.lock(); defer { lock.unlock() }
        if req.what == "block", let num = req.num, !num.isEmpty {
            let key = HostPhoneNumber.matchKey(num)
            snapshot.blocked.removeAll { HostPhoneNumber.matchKey($0) == key }
            if req.on { snapshot.blocked.append(num) }
        } else if req.what == "mute", let thread = req.thread {
            snapshot.muted.removeAll { $0 == thread }
            if req.on { snapshot.muted.append(thread) }
        }
        saveLocked()
        return HostBlockLists(blocked: snapshot.blocked, muted: snapshot.muted, system: false)
    }

    public func blockLists() -> HostBlockLists {
        lock.lock(); defer { lock.unlock() }
        return HostBlockLists(blocked: snapshot.blocked, muted: snapshot.muted, system: false)
    }

    public func syncIdRanges() -> HostSyncIds {
        lock.lock(); defer { lock.unlock() }
        func compress(_ ids: [Int64]) -> [[Int64]] {
            let sorted = ids.sorted()
            guard let first = sorted.first else { return [] }
            var out: [[Int64]] = []
            var start = first
            var prev = first
            for id in sorted.dropFirst() {
                if id == prev + 1 {
                    prev = id
                } else {
                    out.append([start, prev])
                    start = id
                    prev = id
                }
            }
            out.append([start, prev])
            return out
        }
        return HostSyncIds(sms: compress(snapshot.sms.map { $0.id }),
                           calls: compress(snapshot.calls.map { $0.id }))
    }

    // MARK: - Local Contacts Cache

    public func contactsSnapshot() -> (items: [HostContact], version: String) {
        lock.lock(); defer { lock.unlock() }
        return (snapshot.contacts, String(snapshot.contactsVersion))
    }

    public func saveContact(_ c: HostContact) -> HostContact {
        lock.lock(); defer { lock.unlock() }
        var item = c
        if item.id <= 0 {
            item.id = (snapshot.contacts.map { $0.id }.max() ?? 0) + 1
        }
        if let idx = snapshot.contacts.firstIndex(where: { $0.id == item.id }) {
            snapshot.contacts[idx] = item
        } else {
            snapshot.contacts.append(item)
        }
        snapshot.contactsVersion += 1
        saveLocked()
        return item
    }

    public func starContact(id: Int64, on: Bool) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let idx = snapshot.contacts.firstIndex(where: { $0.id == id }) else { return false }
        snapshot.contacts[idx].starred = on
        snapshot.contactsVersion += 1
        saveLocked()
        return true
    }

    public func deleteContact(id: Int64) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let before = snapshot.contacts.count
        snapshot.contacts.removeAll { $0.id == id }
        if snapshot.contacts.count != before {
            snapshot.contactsVersion += 1
            saveLocked()
            return true
        }
        return false
    }

    // MARK: - SIM Profiles

    public func simProfiles() -> [Int: SimEnumerator.UserSimProfile] {
        lock.lock(); defer { lock.unlock() }
        return snapshot.simProfiles
    }

    public func setSimProfile(_ profile: SimEnumerator.UserSimProfile) {
        lock.lock(); defer { lock.unlock() }
        snapshot.simProfiles[profile.slot] = profile
        saveLocked()
    }
}
