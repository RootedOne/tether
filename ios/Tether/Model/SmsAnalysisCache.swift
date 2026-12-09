import Foundation
import TetherCore

/// Persistent off-main-actor cache of SMS category + OTP analysis, keyed by message id and invalidated by FNV-1a body hash.
@MainActor
final class SmsAnalysisCache {
    private struct PendingItem: Sendable {
        let id: Int64
        let addr: String
        let body: String
    }

    private let url: URL?
    private let ioQueue = DispatchQueue(label: "tether.smsAnalysis")
    private var entries: [Int64: SmsAnalysis] = [:]
    private var pendingSave: DispatchWorkItem?
    private var backgroundTask: Task<Void, Never>?
    private var generation: Int = 0

    init(url: URL? = nil) {
        if let url {
            self.url = url
        } else if AppModel.runningTests {
            self.url = nil
        } else {
            let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            self.url = dir.appendingPathComponent("sms-analysis-cache.json")
        }
        load()
    }

    func analysis(for sms: Sms) -> SmsAnalysis? {
        guard let cached = entries[sms.id] else { return nil }
        return cached.bodyHash == SmsClassifier.hashBody(sms.body) ? cached : nil
    }

    @discardableResult
    func analyzeSyncIfNeeded(_ sms: Sms) -> SmsAnalysis {
        if let cached = analysis(for: sms) { return cached }
        let computed = SmsClassifier.analyze(sender: sms.addr, body: sms.body)
        entries[sms.id] = computed
        scheduleSave()
        return computed
    }

    func analyzeInBackground(_ messages: [Sms], onBatchDone: @escaping @MainActor () -> Void) {
        let missing: [PendingItem] = messages.compactMap { m in
            if analysis(for: m) != nil { return nil }
            return PendingItem(id: m.id, addr: m.addr, body: m.body)
        }
        guard !missing.isEmpty else { return }

        backgroundTask?.cancel()
        generation += 1
        let runGen = generation

        backgroundTask = Task.detached(priority: .utility) { [weak self] in
            let chunkSize = 250
            var offset = 0
            while offset < missing.count {
                if Task.isCancelled { return }
                let end = min(offset + chunkSize, missing.count)
                var chunkResults: [Int64: SmsAnalysis] = [:]
                chunkResults.reserveCapacity(end - offset)
                for item in missing[offset..<end] {
                    if Task.isCancelled { return }
                    chunkResults[item.id] = SmsClassifier.analyze(sender: item.addr, body: item.body)
                }
                let finalChunk = chunkResults
                await self?.applyBatch(finalChunk, runGen: runGen, onBatchDone: onBatchDone)
                offset = end
            }
        }
    }

    private func applyBatch(_ chunk: [Int64: SmsAnalysis], runGen: Int, onBatchDone: @MainActor () -> Void) {
        guard generation == runGen else { return }
        for (id, value) in chunk {
            entries[id] = value
        }
        scheduleSave()
        onBatchDone()
    }

    func prune(keeping validIds: Set<Int64>) {
        let before = entries.count
        entries = entries.filter { validIds.contains($0.key) }
        if entries.count != before {
            scheduleSave()
        }
    }

    func wipe() {
        backgroundTask?.cancel()
        backgroundTask = nil
        pendingSave?.cancel()
        pendingSave = nil
        generation += 1
        entries = [:]
        guard let url else { return }
        ioQueue.sync {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func load() {
        guard let url, let data = try? Data(contentsOf: url) else { return }
        if let decoded = try? JSONDecoder().decode([String: SmsAnalysis].self, from: data) {
            var loaded: [Int64: SmsAnalysis] = [:]
            loaded.reserveCapacity(decoded.count)
            for (k, v) in decoded {
                if let id = Int64(k) { loaded[id] = v }
            }
            entries = loaded
        }
    }

    private func scheduleSave() {
        guard let url else { return }
        pendingSave?.cancel()
        let snapshot = Dictionary(uniqueKeysWithValues: entries.map { (String($0.key), $0.value) })
        let work = DispatchWorkItem {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            #if os(iOS)
            try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            #else
            try? data.write(to: url, options: [.atomic])
            #endif
        }
        pendingSave = work
        ioQueue.asyncAfter(deadline: .now() + 2, execute: work)
    }
}
