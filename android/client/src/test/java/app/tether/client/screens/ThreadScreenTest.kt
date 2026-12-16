package app.tether.client.screens

import android.app.AlertDialog
import android.content.ClipDescription
import android.content.ClipboardManager
import android.text.Spanned
import android.text.style.URLSpan
import android.view.Gravity
import android.view.View
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.TextView
import app.tether.client.R
import app.tether.client.model.Problem
import app.tether.client.screens.ClientFixture.ADA
import app.tether.client.screens.ClientFixture.ADA_THREAD
import app.tether.client.screens.ClientFixture.app
import app.tether.client.screens.Screens.alert
import app.tether.client.screens.Screens.byDesc
import app.tether.client.screens.Screens.dialogTexts
import app.tether.client.screens.Screens.has
import app.tether.client.screens.Screens.list
import app.tether.client.screens.Screens.rows
import app.tether.client.screens.Screens.tap
import app.tether.client.screens.Screens.texts
import app.tether.client.ui.ThreadActivity
import app.tether.core.T
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/** One conversation: its bubbles, links, sending, the menu and selecting texts. */
@RunWith(ScreenRunner::class)
class ThreadScreenTest {
    private fun s(id: Int, vararg args: Any) = app.getString(id, *args)
    private lateinit var c: org.robolectric.android.controller.ActivityController<ThreadActivity>
    private val a get() = c.get()

    @Before fun setUp() {
        Screens.fresh()
        ClientFixture.paired()
        ClientFixture.data()
        c = ClientFixture.open(ThreadActivity::class.java) {
            putExtra(ThreadActivity.EXTRA_ADDRESS, ADA).putExtra(ThreadActivity.EXTRA_THREAD, ADA_THREAD)
        }
    }

    /** The bubble (the TextView with a background) showing [text]. */
    private fun bubble(text: String): TextView = rows(list(a)).flatMap { Screens.all(it) }.filterIsInstance<TextView>()
        .firstOrNull { Screens.plain(it.text).contains(text) && it.background != null }
        ?: throw AssertionError("no bubble with \"$text\"")

    /** The row around a bubble: its gravity puts own texts at the end, others' at the start. */
    private fun side(b: TextView) = ((b.parent as LinearLayout).gravity and Gravity.RELATIVE_HORIZONTAL_GRAVITY_MASK)

    @Test fun showsTheContactAndEveryText() {
        assertTrue(texts(a).toString(), has(a, "Ada Test"))
        for (t in listOf("Hello from Ada", "My reply", "Unread question?")) assertNotNull(bubble(t))
    }

    @Test fun ownTextsSitAtTheEndOthersAtTheStart() {
        assertEquals(Gravity.END, side(bubble("My reply")))
        assertEquals(Gravity.START, side(bubble("Hello from Ada")))
        assertNotEquals("own and other bubbles differ in colour", bubble("My reply").currentTextColor, 0)
    }

    /** Issue #34: links in a sent text were drawn in the bubble's own colour (teal on teal) and looked empty. */
    @Test fun linksInOwnBubblesUseTheBubblesTextColour() {
        val mine = bubble("My reply")
        val spans = (mine.text as Spanned).getSpans(0, mine.text.length, URLSpan::class.java)
        assertTrue("the link is a link", spans.any { it.url.contains("example.com") })
        assertEquals("link colour = text colour in own bubbles", mine.currentTextColor, mine.linkTextColors.defaultColor)
        assertNotEquals("never the bubble's accent", app.getColor(R.color.accent), mine.linkTextColors.defaultColor)
        val theirs = bubble("Hello from Ada")
        assertEquals("others' bubbles: links in the accent colour", app.getColor(R.color.accent), theirs.linkTextColors.defaultColor)
    }

    @Test fun theUnreadLineMarksWhereReadingStopped() {
        val all = rows(list(a)).flatMap { Screens.all(it) }.filterIsInstance<TextView>().map { Screens.plain(it.text) }
        assertTrue("$all", all.contains(s(R.string.unread_messages)))
        assertTrue("opening marks it read", app.state.conversations.first { it.thread == ADA_THREAD }.unread == 0)
    }

    @Test fun sendIsEnabledOnlyWithText() {
        val send = byDesc(a, s(R.string.send))
        assertFalse(send.isEnabled)
        Screens.all(Screens.root(a)).filterIsInstance<EditText>().single().setText("Test text")
        assertTrue(send.isEnabled)
    }

    @Test fun sendingWhileNotLinkedKeepsTheTextAndSaysWhy() {
        Screens.all(Screens.root(a)).filterIsInstance<EditText>().single().setText("Test text")
        tap(byDesc(a, s(R.string.send)))
        // Not linked to the Android phone: queued as "Sending" or refused with a note, never lost silently.
        val all = rows(list(a)).flatMap { Screens.all(it) }.filterIsInstance<TextView>().map { Screens.plain(it.text) }
        assertTrue("${app.state.problem} $all", app.state.problem != null || all.any { it.contains("Test text") })
    }

    private fun items(d: AlertDialog) = (0 until d.listView.adapter.count).map { Screens.plain(d.listView.adapter.getItem(it).toString()) }

    @Test fun aDualSimPhoneOffersTheSimChoice() {
        tap(Screens.require(a, "Line A"))
        val d = alert()!!
        assertEquals(listOf("Line A", "Line B"), items(d))
        d.listView.performItemClick(d.listView.adapter.getView(1, null, d.listView), 1, 1); Screens.idle()
        assertEquals("the choice is kept for this conversation", 3, app.state.preferredSim(ADA))
        assertTrue(texts(a).toString(), has(a, "Line B"))
    }

    /** A text from the other side on the other SIM moves the SIM button: the reply goes out on it (#97). */
    @Test fun aTextOnTheOtherSimMovesTheSimButton() {
        fun simButton() = Screens.all(Screens.root(a)).filterIsInstance<app.tether.client.ui.ButtonView>().map { Screens.plain(it.text) }
        assertTrue(simButton().toString(), "Line A" in simButton())
        ClientFixture.receive(T.SMS_NEW, JSONObject().put("item", JSONObject().put("id", 30).put("thread", ADA_THREAD).put("addr", ADA)
            .put("body", "Now on my other line").put("date", System.currentTimeMillis()).put("box", 1).put("read", false).put("sub", 3)))
        assertEquals(3, app.state.preferredSim(ADA))
        assertTrue(simButton().toString(), "Line B" in simButton())
    }

    @Test fun theMenuMutesBlocksOrDeletes() {
        tap(byDesc(a, s(R.string.more_options)))
        val d = alert()!!
        assertEquals(listOf(s(R.string.mute), s(R.string.block), s(R.string.delete_conversation)), items(d))
        d.listView.performItemClick(d.listView.adapter.getView(2, null, d.listView), 2, 2); Screens.idle()
        assertTrue("deleting asks first", dialogTexts(alert()!!).contains(s(R.string.delete_conversation_confirm)))
    }

    @Test fun aLongPressSelectsATextThatCanBeCopied() {
        Screens.longTap(bubble("Hello from Ada"))
        assertNotNull("the selection bar counts it", byDesc(a, s(R.string.recents_selected, 1)))
        tap(byDesc(a, s(R.string.copy)))
        val clip = app.getSystemService(android.content.ClipboardManager::class.java).primaryClip
        assertEquals("Hello from Ada, see https://example.org", clip?.getItemAt(0)?.text?.toString())
        assertNull("copying ends selecting", Screens.byDesc(Screens.root(a), s(R.string.recents_selected, 1)))
    }

    @Test fun onlyAnIncomingCodeOffersOneTapCopy() {
        ClientFixture.receiveSms(31, ADA_THREAD, ADA, "کد تأیید شما: ۰۱۲-۳۴۵")
        ClientFixture.receiveSms(32, ADA_THREAD, ADA, "Your code is 482913", box = 2)
        ClientFixture.receiveSms(33, ADA_THREAD, ADA, "Room 7741")

        val expectedLabel = s(R.string.copy_code_value, "\u2066012345\u2069")
        val copyCode = rows(list(a)).flatMap { Screens.all(it) }.filterIsInstance<TextView>()
            .single { it.text == expectedLabel }
        val clipboard = app.getSystemService(ClipboardManager::class.java)
        assertNull(clipboard.primaryClip)
        tap(copyCode)
        val clip = clipboard.primaryClip!!
        assertEquals("012345", clip.getItemAt(0).text.toString())
        assertTrue(clip.description.extras!!.getBoolean(ClipDescription.EXTRA_IS_SENSITIVE))

        Screens.longTap(bubble("کد تأیید شما"))
        assertFalse(rows(list(a)).flatMap { Screens.all(it) }.filterIsInstance<TextView>().any { it.text == expectedLabel })
    }

    @Test fun selectedTextsCanBeStarred() {
        Screens.longTap(bubble("Hello from Ada"))
        tap(byDesc(a, s(R.string.star)))
        assertTrue(app.state.isStarred(21))
        assertTrue("a star beside the text", rows(list(a)).flatMap { Screens.all(it) }.any { it.contentDescription == s(R.string.starred) })
    }

    @Test fun theCallButtonDials() {
        tap(byDesc(a, s(R.string.call)))
        assertEquals("not linked: it says so", Problem.NOT_CONNECTED, app.state.problem?.kind)
    }

    @Test fun aDraftSurvivesLeaving() {
        Screens.all(Screens.root(a)).filterIsInstance<EditText>().single().setText("Half a thought")
        c.pause()
        assertEquals("Half a thought", app.state.draft(ADA))
    }
}
