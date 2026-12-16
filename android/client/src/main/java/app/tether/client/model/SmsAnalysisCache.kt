package app.tether.client.model

import app.tether.core.Sms
import app.tether.core.SmsAnalysis
import app.tether.core.SmsCategory
import app.tether.core.SmsClassifier
import org.json.JSONObject
import java.io.File
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executor
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Persistent, off-main-thread SMS classification + OTP cache keyed by message id and 64-bit FNV-1a body hash
 * (matching Swift `SmsAnalysisCache`). Stale entries whose body hash changed are recomputed automatically.
 */
class SmsAnalysisCache(
    private val file: File,
    private val worker: Executor = Executors.newSingleThreadExecutor { r -> Thread(r, "sms-analysis").apply { isDaemon = true } },
    private val saveDelayMs: Long = 1_000L,
) {
    private val entries = ConcurrentHashMap<Long, SmsAnalysis>()
    private val saveQueued = AtomicBoolean(false)
    @Volatile private var dirty = false

    init {
        worker.execute { load() }
    }

    /** Returns the cached analysis if present and its FNV-1a body hash matches, else null without blocking. */
    fun get(sms: Sms): SmsAnalysis? {
        val hit = entries[sms.id] ?: return null
        return if (hit.bodyHash == SmsClassifier.hashBody(sms.body)) hit else null
    }

    /** Returns cached analysis or computes, stores, and queues persistence synchronously (for live incoming SMS). */
    fun analyzeNow(sms: Sms): SmsAnalysis {
        val hash = SmsClassifier.hashBody(sms.body)
        val hit = entries[sms.id]
        if (hit != null && hit.bodyHash == hash) return hit
        val fresh = SmsClassifier.analyze(sms.addr, sms.body)
        entries[sms.id] = fresh
        scheduleSave()
        return fresh
    }

    /** Classifies any uncached or stale incoming messages on [worker], invoking [onReady] once if anything changed. */
    fun warm(messages: List<Sms>, onReady: () -> Unit) {
        val snapshot = ArrayList(messages)
        worker.execute {
            var changed = false
            for (m in snapshot) {
                val hash = SmsClassifier.hashBody(m.body)
                val hit = entries[m.id]
                if (hit == null || hit.bodyHash != hash) {
                    entries[m.id] = SmsClassifier.analyze(m.addr, m.body)
                    changed = true
                }
            }
            if (entries.size > snapshot.size + PRUNE_SLACK) {
                val keep = snapshot.mapTo(HashSet()) { it.id }
                if (entries.keys.retainAll(keep)) changed = true
            }
            if (changed) {
                scheduleSave()
                onReady()
            }
        }
    }

    fun clear() {
        entries.clear()
        dirty = false
        worker.execute { runCatching { file.delete() } }
    }

    internal fun flushNow() {
        dirty = false
        saveQueued.set(false)
        write()
    }

    private fun load() {
        runCatching {
            if (!file.exists()) return
            val root = JSONObject(file.readText())
            val keys = root.keys()
            while (keys.hasNext()) {
                val k = keys.next()
                val id = k.toLongOrNull() ?: continue
                val o = root.optJSONObject(k) ?: continue
                val cat = runCatching { SmsCategory.valueOf(o.optString("c")) }.getOrNull() ?: continue
                val hash = o.optLong("h", 0L)
                val otp = if (o.has("o") && !o.isNull("o")) o.optString("o") else null
                entries.putIfAbsent(id, SmsAnalysis(cat, otp, hash))
            }
        }
    }

    private fun scheduleSave() {
        dirty = true
        if (!saveQueued.compareAndSet(false, true)) return
        worker.execute {
            if (saveDelayMs > 0L) runCatching { Thread.sleep(saveDelayMs) }
            saveQueued.set(false)
            if (dirty) {
                dirty = false
                write()
            }
        }
    }

    private fun write() {
        runCatching {
            val root = JSONObject()
            for ((id, a) in entries) {
                val o = JSONObject().put("c", a.category.name).put("h", a.bodyHash)
                a.otpCode?.let { o.put("o", it) }
                root.put(id.toString(), o)
            }
            file.parentFile?.mkdirs()
            val tmp = File(file.path + ".tmp")
            tmp.writeText(root.toString())
            if (!tmp.renameTo(file)) {
                file.writeText(root.toString())
                tmp.delete()
            }
        }
    }

    companion object {
        private const val PRUNE_SLACK = 500
    }
}
