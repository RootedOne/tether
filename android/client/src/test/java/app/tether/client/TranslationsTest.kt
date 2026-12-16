package app.tether.client

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * Best-effort translations (Turkish, #39): a missing string is fine, it shows in English, but a string that is there
 * must take the same placeholders as the English one (a wrong one crashes String.format), and there must be no key
 * English does not have. App names are never translated.
 */
class TranslationsTest {
    private val res = File("src/main/res")
    private val placeholder = Regex("""%%|%(?:\d+\$)?[-#+ 0,(]*\d*(?:\.\d+)?[sdfxc]""")

    private fun strings(dir: String): Map<String, String> =
        Regex("""<string name="([^"]+)"[^>]*>(.*?)</string>""", RegexOption.DOT_MATCHES_ALL)
            .findAll(File(res, "$dir/strings.xml").readText()).associate { it.groupValues[1] to it.groupValues[2] }

    @Test fun turkishMatchesEnglish() {
        val en = strings("values")
        val tr = strings("values-tr")
        assertTrue("values-tr has no strings", tr.isNotEmpty())
        assertEquals("keys English does not have", emptySet<String>(), tr.keys - en.keys)
        assertTrue("app names stay untranslated", "app_name" !in tr && "dialer_label" !in tr)
        for ((key, text) in tr) {
            assertEquals("placeholders of $key", placeholder.findAll(en.getValue(key)).map { it.value }.sorted().toList(),
                placeholder.findAll(text).map { it.value }.sorted().toList())
        }
    }

    @Test fun persianMatchesEnglish() {
        val enRaw = File(res, "values/strings.xml").readText()
        val nonTranslatable = Regex("""<string name="([^"]+)"[^>]*translatable="false"[^>]*>""")
            .findAll(enRaw).mapTo(HashSet()) { it.groupValues[1] }
        val en = strings("values")
        val fa = strings("values-fa")
        assertTrue("values-fa has no strings", fa.isNotEmpty())
        assertEquals("keys English does not have", emptySet<String>(), fa.keys - en.keys)
        assertEquals("keys missing in Persian", emptySet<String>(), (en.keys - nonTranslatable - setOf("app_name", "dialer_label")) - fa.keys)
        for ((key, text) in fa) {
            assertEquals("placeholders of $key",
                placeholder.findAll(en.getValue(key)).map { it.value }.filterNot { it == "%%" }.sorted().toList(),
                placeholder.findAll(text).map { it.value }.filterNot { it == "%%" }.sorted().toList())
        }
    }
}
