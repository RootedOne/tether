package app.tether.client.model

import app.tether.core.SmsCategory
import app.tether.core.SmsClassifier
import org.json.JSONArray
import org.json.JSONObject

/**
 * The Messages list's chips: automatic categories (Personal, Codes, Banking, Ads, Other) and the user's own folders.
 * Pure rules, no Android calls, so they are unit tested; [ChatSort] keeps the user's choices.
 */
enum class ChatCategory { PERSONAL, CODES, BANKING, ADS, OTHER }

/**
 * A folder the user made: the chats picked for it ([threads]) plus every chat of a kind: [contacts] (from a saved
 * contact), [others] (from a number or sender not in the contacts), [unread] (with unread texts), except the chats
 * taken out of it by hand ([excluded]: a kind brought them in, the user did not want them).
 */
data class ChatFolder(val id: Long, val name: String, val threads: Set<Long> = emptySet(), val contacts: Boolean = false,
                      val others: Boolean = false, val unread: Boolean = false, val excluded: Set<Long> = emptySet()) {
    /** Whether a kind of this folder takes the chat (picked or not). */
    fun byKind(isContact: Boolean, unreadCount: Int) = (contacts && isContact) || (others && !isContact) || (unread && unreadCount > 0)

    fun has(thread: Long, isContact: Boolean, unreadCount: Int): Boolean =
        thread in threads || (thread !in excluded && byKind(isContact, unreadCount))

    /** [thread] put in (on) or taken out: picked, or left out although a kind would take it. */
    fun with(thread: Long, on: Boolean) =
        if (on) copy(threads = threads + thread, excluded = excluded - thread) else copy(threads = threads - thread, excluded = excluded + thread)

    fun toJson(): JSONObject = JSONObject().put("id", id).put("name", name).put("threads", JSONArray(threads.toList()))
        .put("contacts", contacts).put("others", others).put("unread", unread).put("excluded", JSONArray(excluded.toList()))

    companion object {
        private fun ids(a: JSONArray?) = a?.let { (0 until it.length()).mapTo(HashSet()) { i -> it.getLong(i) } } ?: emptySet<Long>()
        fun of(o: JSONObject) = ChatFolder(o.getLong("id"), o.optString("name"), ids(o.optJSONArray("threads")),
            o.optBoolean("contacts"), o.optBoolean("others"), o.optBoolean("unread"), ids(o.optJSONArray("excluded")))
    }
}

object ChatRules {
    /**
     * A sender that is a person's phone: at least 8 digits (with an optional +), nothing else. Carriers, banks and
     * services send from names ("MyBank") or short numbers ("3000", "98765").
     */
    fun personLike(address: String): Boolean {
        val a = address.filterNot { it == ' ' || it == '-' || it == '(' || it == ')' }
        return Regex("""\+?\d{8,15}""").matches(a)
    }

    private val code = Regex("""(?i)\b(code|otp|verification|verify|passcode|password|pin|2fa)\b|کد|رمز|یکبار|يکبار|تایید|تأیید""")
    /** 4–8 digits, Latin, Persian or Arabic, not part of an amount (1,200) or a date. */
    private val codeNumber = Regex("""(?<![0-9۰-۹٠-٩,./٬])[0-9۰-۹٠-٩]{4,8}(?![0-9۰-۹٠-٩,./٬])""")
    private val banking = Regex("""(?i)\b(bank|account|acct|balance|deposit|withdrawal|withdrawn|debit|credit|card|transaction|transfer|purchase|iban)\b|بانک|حساب|موجودی|مانده|واریز|برداشت|کارت|انتقال|خرید|ریال|تومان""")

    /** A one-time code text: says it is a code (any language here) and holds a 4–8 digit number. */
    fun isCode(body: String): Boolean = code.containsMatchIn(body) && codeNumber.containsMatchIn(body)

    /** A bank text: an account, a card, a balance or a payment. */
    fun isBanking(body: String): Boolean = banking.containsMatchIn(body)

    /**
     * The category of a chat: [PERSONAL][ChatCategory.PERSONAL] for a contact or a phone number that writes like a
     * person; for the rest, by what its latest texts ([bodies], newest first, the first 10 read) are: mostly about
     * money → Banking, else mostly codes → Codes; a named or short sender with neither → Other. A bank that sends both
     * codes and payments goes by the larger count (a tie: Banking).
     */
    fun classify(address: String, isContact: Boolean, bodies: List<String>, categoryOf: ((String) -> SmsCategory)? = null): ChatCategory {
        if (isContact) return ChatCategory.PERSONAL
        val recent = bodies.take(10)
        val isAd = BooleanArray(recent.size) { i ->
            val cat = categoryOf?.invoke(recent[i]) ?: SmsClassifier.classify(address, recent[i])
            cat == SmsCategory.ADS
        }
        val ads = isAd.count { it }
        val bank = recent.indices.count { !isAd[it] && isBanking(recent[it]) }
        val codes = recent.indices.count { !isAd[it] && isCode(recent[it]) && !isBanking(recent[it]) }
        val person = personLike(address)
        // A person's number needs most of its texts to be automatic before it leaves Personal.
        val need = if (person) (recent.size + 1) / 2 else 1
        return when {
            ads >= need && ads >= bank && ads >= codes -> ChatCategory.ADS
            bank >= need && bank >= codes -> ChatCategory.BANKING
            codes >= need -> ChatCategory.CODES
            person -> ChatCategory.PERSONAL
            else -> ChatCategory.OTHER
        }
    }
}

/**
 * The user's choices for the Messages chips, kept as JSON by [save] (SharedPreferences in the app):
 * - [moved]: the categories set by hand for a chat, over the automatic one. Several at once, or none: then the chat is
 *   only in All (it is never out of All).
 * - [folders]: the user's own folders (they can be deleted; the categories cannot, only hidden).
 * - [order]: the chips' order after All ("c:<CATEGORY>", "f:<id>"); [hidden]: categories whose chip is hidden.
 */
class ChatSort(json: String?, private val save: (String) -> Unit) {
    var moved: Map<Long, Set<ChatCategory>> = emptyMap(); private set
    var folders: List<ChatFolder> = emptyList(); private set
    var order: List<String> = emptyList(); private set
    var hidden: Set<ChatCategory> = emptySet(); private set

    init {
        runCatching {
            val o = JSONObject(json ?: "{}")
            moved = o.optJSONObject("moved")?.let { m -> m.keys().asSequence().mapNotNull { k ->
                runCatching {
                    // A set of categories; builds before multiple categories kept one name.
                    val v = m.get(k)
                    k.toLong() to if (v is JSONArray) (0 until v.length()).mapNotNullTo(LinkedHashSet()) { i -> cat(v.optString(i)) }
                        else setOfNotNull(cat(v.toString()))
                }.getOrNull() }.toMap() } ?: emptyMap()
            folders = o.optJSONArray("folders")?.let { a -> (0 until a.length()).map { ChatFolder.of(a.getJSONObject(it)) } } ?: emptyList()
            order = o.optJSONArray("order")?.let { a -> (0 until a.length()).map { a.getString(it) } } ?: emptyList()
            hidden = o.optJSONArray("hidden")?.let { a -> (0 until a.length()).mapNotNullTo(HashSet()) { cat(a.optString(it)) } } ?: emptySet()
        }
    }

    private fun cat(name: String) = runCatching { ChatCategory.valueOf(name) }.getOrNull()

    /** A chat's categories: the ones set by hand (maybe none), else the automatic one. */
    fun categories(
        thread: Long,
        address: String,
        isContact: Boolean,
        categoryOf: ((String) -> SmsCategory)? = null,
        bodies: () -> List<String>,
    ): Set<ChatCategory> = moved[thread] ?: setOf(ChatRules.classify(address, isContact, bodies(), categoryOf))

    fun category(thread: Long, address: String, isContact: Boolean, bodies: () -> List<String>): ChatCategory? =
        categories(thread, address, isContact, bodies = bodies).firstOrNull()

    /** Puts [threads] in exactly [to] (empty: in no category, only All); null: back to the automatic category. */
    fun move(threads: Collection<Long>, to: Set<ChatCategory>?) {
        moved = moved.toMutableMap().apply { threads.forEach { if (to == null) remove(it) else put(it, to.toSet()) } }
        persist()
    }

    /** Adds (or replaces, by id) [f]. */
    fun put(f: ChatFolder) { folders = folders.filterNot { it.id == f.id } + f; persist() }
    fun remove(id: Long) { folders = folders.filterNot { it.id == id }; order = order - "f:$id"; persist() }
    fun newId(): Long = (folders.maxOfOrNull { it.id } ?: 0) + 1

    /** Puts [threads] in folder [id], or takes them out when [on] is false (also those a kind of it brings in). */
    fun setIn(id: Long, threads: Collection<Long>, on: Boolean) {
        val f = folders.firstOrNull { it.id == id } ?: return
        put(threads.fold(f) { acc, t -> acc.with(t, on) })
    }

    /**
     * Every chip after All, in the user's order: those in [order] first, then the rest (categories, then folders by
     * age) at the end. Hidden categories included (the chip row leaves them out, the arranging screen shows them).
     */
    fun chips(): List<String> {
        val all = ChatCategory.values().map { "c:${it.name}" } + folders.sortedBy { it.id }.map { "f:${it.id}" }
        return order.filter { it in all } + all.filterNot { it in order }
    }

    /** The chips in this order from now on. */
    fun arrange(keys: List<String>) { order = keys; persist() }

    /** Hides (or shows again) the chip of category [c]; its chats stay in All and in their other chips. */
    fun setHidden(c: ChatCategory, on: Boolean) { hidden = if (on) hidden + c else hidden - c; persist() }

    /** Forgets deleted chats, so their ids do not linger in the choices. */
    fun forget(threads: Collection<Long>) {
        val gone = threads.toSet()
        val m = moved.filterKeys { it !in gone }
        val f = folders.map { it.copy(threads = it.threads - gone, excluded = it.excluded - gone) }
        if (m != moved || f != folders) { moved = m; folders = f; persist() }
    }

    private fun persist() {
        val m = JSONObject().apply { moved.forEach { (t, c) -> put(t.toString(), JSONArray(c.map { it.name })) } }
        save(JSONObject().put("moved", m).put("folders", JSONArray(folders.map { it.toJson() }))
            .put("order", JSONArray(order)).put("hidden", JSONArray(hidden.map { it.name })).toString())
    }
}
