package app.tether.client

import app.tether.client.model.ChatCategory
import app.tether.client.model.ChatFolder
import app.tether.client.model.ChatRules
import app.tether.client.model.ChatSort
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** The Messages chips: automatic categories, chats moved by hand, the user's folders. */
class ChatSortTest {
    @Test fun aContactIsAlwaysPersonal() {
        assertEquals(ChatCategory.PERSONAL, ChatRules.classify("+989120000000", true, listOf("Your code is 482913")))
    }

    @Test fun aPhoneNumberWritingLikeAPersonIsPersonal() {
        assertEquals(ChatCategory.PERSONAL, ChatRules.classify("+98 935 000 0000", false, listOf("Is the apartment still available?", "Call me")))
        // One code among people's texts does not move it.
        assertEquals(ChatCategory.PERSONAL, ChatRules.classify("09350000000", false, listOf("Code 1234 for the gate", "See you", "ok")))
    }

    @Test fun namedSendersGoByWhatTheyWrite() {
        assertEquals(ChatCategory.CODES, ChatRules.classify("Google", false, listOf("G-482913 is your Google verification code.")))
        assertEquals(ChatCategory.CODES, ChatRules.classify("Digikala", false, listOf("کد ورود شما: 52931")))
        assertEquals(ChatCategory.BANKING, ChatRules.classify("MyBank", false, listOf("Withdrawal 1,200,000 from account 0123. Balance 5,400,000")))
        assertEquals(ChatCategory.BANKING, ChatRules.classify("98700", false, listOf("برداشت: ۱۲۰٬۰۰۰ ریال\nمانده: ۵٬۴۰۰٬۰۰۰")))
        assertEquals(ChatCategory.OTHER, ChatRules.classify("Irancell", false, listOf("Get 10 GB for only 50,000 this week!")))
        assertEquals(ChatCategory.ADS, ChatRules.classify("50004000", false, listOf("جشنواره فروش ویژه! لغو۱۱")))
        assertEquals(ChatCategory.ADS, ChatRules.classify("983000123", false, listOf("حراج بهاره و پیشنهاد ویژه")))
        assertEquals(ChatCategory.OTHER, ChatRules.classify("3000", false, emptyList()))
    }

    @Test fun aBankSendingCodesAndPaymentsGoesByTheLargerCount() {
        val bank = listOf("Purchase 450,000 card 6037. Balance 1,000,000", "Your one-time password: 845123", "Deposit 2,000,000 to account 0123")
        assertEquals(ChatCategory.BANKING, ChatRules.classify("MyBank", false, bank))
        val mostlyCodes = listOf("Your code: 111111", "Your code: 222222", "Your code: 333333", "Card 6037 purchase 10,000")
        assertEquals(ChatCategory.CODES, ChatRules.classify("MyBank", false, mostlyCodes))
    }

    @Test fun aNumberOrAmountIsNotACode() {
        assertFalse(ChatRules.isCode("Meet at 1230"))
        assertFalse("amounts are not codes", ChatRules.isCode("Your code price is 1,200,000"))
        assertTrue(ChatRules.isCode("Your verification code is 4821"))
        assertTrue("Persian digits", ChatRules.isCode("کد تایید شما: ۵۲۹۳۱"))
        assertFalse("a Persian amount", ChatRules.isCode("کد خرید: ۱۲۰٬۰۰۰ ریال"))
    }

    @Test fun aChatMovedByHandStaysThere() {
        var saved = ""
        val s = ChatSort(null) { saved = it }
        s.move(listOf(7L), setOf(ChatCategory.OTHER))
        assertEquals(ChatCategory.OTHER, s.category(7, "+989120000000", true) { emptyList() })
        val again = ChatSort(saved) {}
        assertEquals(ChatCategory.OTHER, again.category(7, "+989120000000", true) { emptyList() })
        again.move(listOf(7L), null)
        assertEquals(ChatCategory.PERSONAL, again.category(7, "+989120000000", true) { emptyList() })
    }

    @Test fun foldersHoldPickedChatsAndKinds() {
        var saved = ""
        val s = ChatSort(null) { saved = it }
        s.put(ChatFolder(s.newId(), "Family", threads = setOf(1, 2)))
        s.put(ChatFolder(s.newId(), "Unknown", others = true))
        val again = ChatSort(saved) {}
        val (family, unknown) = again.folders
        assertEquals("Family", family.name)
        assertTrue(family.has(1, isContact = true, unreadCount = 0))
        assertFalse(family.has(3, isContact = true, unreadCount = 5))
        assertTrue(unknown.has(9, isContact = false, unreadCount = 0))
        assertFalse(unknown.has(9, isContact = true, unreadCount = 0))
        again.setIn(family.id, listOf(3L), true)
        assertTrue(again.folders.first { it.id == family.id }.has(3, true, 0))
        again.forget(listOf(1L, 3L))
        assertEquals(setOf(2L), again.folders.first { it.id == family.id }.threads)
        again.remove(unknown.id)
        assertEquals(1, again.folders.size)
    }

    @Test fun unreadFolderTakesChatsWithUnreadTexts() {
        val f = ChatFolder(1, "Unread", unread = true)
        assertTrue(f.has(5, false, 2)); assertFalse(f.has(5, false, 0))
    }

    @Test fun aChatCanBeInSeveralCategoriesOrNone() {
        val s = ChatSort(null) {}
        s.move(listOf(7L), setOf(ChatCategory.PERSONAL, ChatCategory.BANKING))
        assertEquals(setOf(ChatCategory.PERSONAL, ChatCategory.BANKING), s.categories(7, "MyBank", false) { emptyList() })
        s.move(listOf(7L), emptySet())
        assertEquals("out of every category: only in All", emptySet<ChatCategory>(), s.categories(7, "+989120000000", true) { emptyList() })
        s.move(listOf(7L), null)
        assertEquals(setOf(ChatCategory.PERSONAL), s.categories(7, "+989120000000", true) { emptyList() })
    }

    @Test fun readsTheChoicesOfTheFirstBuild() {
        val s = ChatSort("""{"moved":{"7":"OTHER"},"folders":[]}""") {}
        assertEquals(setOf(ChatCategory.OTHER), s.categories(7, "+989120000000", true) { emptyList() })
    }

    @Test fun chipsKeepTheUsersOrderAndHiddenCategoriesStay() {
        var saved = ""
        val s = ChatSort(null) { saved = it }
        s.put(ChatFolder(1, "Family"))
        assertEquals(listOf("c:PERSONAL", "c:CODES", "c:BANKING", "c:ADS", "c:OTHER", "f:1"), s.chips())
        s.arrange(listOf("f:1", "c:BANKING"))
        assertEquals("the ones not arranged follow", listOf("f:1", "c:BANKING", "c:PERSONAL", "c:CODES", "c:ADS", "c:OTHER"), s.chips())
        s.setHidden(ChatCategory.CODES, true)
        val again = ChatSort(saved) {}
        assertEquals(listOf("f:1", "c:BANKING", "c:PERSONAL", "c:CODES", "c:ADS", "c:OTHER"), again.chips())
        assertEquals(setOf(ChatCategory.CODES), again.hidden)
        again.put(ChatFolder(2, "Work"))
        assertEquals("a new folder comes last", "f:2", again.chips().last())
        again.remove(1)
        assertFalse("a deleted folder leaves the order", "f:1" in again.chips())
    }

    @Test fun aChatAFolderTakesByKindCanBeLeftOut() {
        var saved = ""
        val s = ChatSort(null) { saved = it }
        s.put(ChatFolder(1, "People", contacts = true))
        assertTrue(s.folders[0].has(7, isContact = true, unreadCount = 0))
        s.setIn(1, listOf(7L, 8L), false)
        val again = ChatSort(saved) {}
        assertFalse("taken out by hand", again.folders[0].has(7, true, 0))
        assertTrue("the others of its kind stay", again.folders[0].has(9, true, 0))
        again.setIn(1, listOf(7L), true)
        assertTrue("and back in", again.folders[0].has(7, true, 0))
        again.forget(listOf(8L))
        assertEquals(emptySet<Long>(), again.folders[0].excluded)
    }
}
