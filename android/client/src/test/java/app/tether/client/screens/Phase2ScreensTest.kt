package app.tether.client.screens

import android.app.Activity
import android.app.NotificationManager
import android.os.Looper
import android.widget.Switch
import android.widget.TextView
import app.tether.client.ClientApp
import app.tether.client.Notifier
import app.tether.client.R
import app.tether.client.link.BleCentral
import app.tether.client.model.ClientState
import app.tether.client.model.Problem
import app.tether.client.screens.ClientFixture.app
import app.tether.client.screens.Screens.alert
import app.tether.client.screens.Screens.byDesc
import app.tether.client.screens.Screens.has
import app.tether.client.screens.Screens.tap
import app.tether.client.screens.Screens.texts
import app.tether.client.ui.MainActivity
import app.tether.client.ui.UssdActivity
import app.tether.client.ui.describe
import app.tether.core.LeftBehindPolicy
import app.tether.core.T
import app.tether.core.ext.HelperHealthState
import app.tether.core.ext.LanState
import app.tether.core.ext.SimTelemetry
import app.tether.core.ext.TelemetryState
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import java.time.Duration

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], application = ClientApp::class)
class Phase2ScreensTest {
    private fun s(id: Int, vararg a: Any) = app.getString(id, *a)
    private fun nm() = app.getSystemService(NotificationManager::class.java)
    private fun rawTexts(a: Activity) = Screens.all(Screens.root(a)).filterIsInstance<TextView>().map { it.text.toString() }

    @Before fun setUp() {
        ClientFixture.paired()
        ClientFixture.data()
        Screens.clearStarted()
    }

    @Test fun helperOfflineAndEcoBannersShowOnLinkAndKeypadAndLinkTelemetryRenders() {
        val c = ClientFixture.open(MainActivity::class.java)
        val a = c.get()
        app.onState(BleCentral.State.CONNECTED)
        app.state.updateTelemetry(TelemetryState(
            sims = listOf(SimTelemetry(0, 4, "IR-MCI", "LTE", "in"), SimTelemetry(1, 3, "Irancell", "4G", "out")),
            bat = 14, chg = false, hs = true, vpn = true, hlp = HelperHealthState.DEAD_AFTER_REBOOT, eco = true,
        ))
        Screens.idle()

        // Paired app opens on Recents (no host alert banners); Keypad shows both banners.
        assertFalse(has(a, s(R.string.helper_offline_reboot)))
        tap(byDesc(a, s(R.string.tab_keypad)))
        assertTrue(texts(a).toString(), has(a, s(R.string.helper_offline_reboot)))
        assertTrue(texts(a).toString(), has(a, s(R.string.eco_banner)))

        // Messages tab does not show host alerts; shows Ads chip once an ad SMS is cached.
        ClientFixture.receiveSms(499, 499, "50004000", "حراج ویژه بهاره لغو۱۱")
        tap(byDesc(a, s(R.string.tab_messages)))
        assertFalse(has(a, s(R.string.helper_offline_reboot)))
        assertFalse(has(a, s(R.string.eco_banner)))
        assertTrue(texts(a).toString(), has(a, s(R.string.chats_ads)))

        // Link tab shows banners, telemetry summary card, LTR battery, and safeguards.
        tap(byDesc(a, s(R.string.tab_link)))
        assertTrue(has(a, s(R.string.helper_offline_reboot)))
        assertTrue(has(a, s(R.string.eco_banner)))
        val all = rawTexts(a).joinToString("\n")
        assertTrue(all, "IR-MCI" in all && "\u20664/4 LTE\u2069" in all)
        assertTrue(all, "Irancell" in all && s(R.string.no_service) in all)
        assertTrue(all, "\u206614%\u2069" in all)
        assertTrue(all, s(R.string.eco_badge) in all && s(R.string.hotspot) in all && s(R.string.vpn_short) in all)
        app.state.updateLan(LanState.ACTIVE, 4096L)
        Screens.idle()
        assertTrue(texts(a).toString(), has(a, s(R.string.lan_sync_active)))
        app.state.updateLan(LanState.CONNECTING)
        Screens.idle()
        assertTrue(texts(a).toString(), has(a, s(R.string.lan_sync_connecting)))

        // Foreground link notification summary includes LTR-isolated signal and battery.
        val summary = app.notifier.linkNotificationText()
        assertTrue(summary, "\u20664/4 LTE\u2069" in summary && "\u206614%\u2069" in summary)
        // Low-battery notification reads effectiveBattery from telemetry even without status.battery.
        app.notifier.batteryAlert = 20
        assertTrue(nm().activeNotifications.any { it.tag == Notifier.TAG_BATTERY })

        // Cycle UNPAIRED & STOPPED messages.
        app.state.updateTelemetry(TelemetryState(hlp = HelperHealthState.UNPAIRED))
        Screens.idle()
        assertTrue(has(a, s(R.string.helper_offline_unpaired)))
        app.state.updateTelemetry(TelemetryState(hlp = HelperHealthState.STOPPED))
        Screens.idle()
        assertTrue(has(a, s(R.string.helper_offline_stopped)))

        // Grace window picker updates preference & policy.
        tap(byDesc(a, s(R.string.left_behind_grace)))
        val d = alert()!!
        d.listView.performItemClick(d.listView.adapter.getView(2, null, d.listView), 2, 2); Screens.idle()
        assertEquals(LeftBehindPolicy.GRACE_CHOICES[2], app.notifier.leftBehindGraceSeconds)
        assertEquals(LeftBehindPolicy.GRACE_CHOICES[2], app.leftBehind.graceSeconds)

        // Toggle Left-behind switch off hides grace row; toggle auto-mute ads off updates pref.
        val switches = Screens.all(Screens.root(a)).filterIsInstance<Switch>()
        switches.first { it.text == s(R.string.left_behind_alert) }.isChecked = false
        Screens.idle()
        assertFalse(app.notifier.leftBehindEnabled)
        Screens.all(Screens.root(a)).filterIsInstance<Switch>().first { it.text == s(R.string.auto_mute_ads) }.isChecked = false
        assertFalse(app.notifier.autoMuteAds)

        // Disconnect clears telemetry banners.
        app.state.linkDown()
        Screens.idle()
        assertFalse(has(a, s(R.string.helper_offline_stopped)))
    }

    @Test fun autoMuteAdsSuppressesOnlyAdsAndLeftBehindFiresOnUnexpectedDrop() {
        app.notifier.autoMuteAds = true
        ClientFixture.receiveSms(501, 501, "50004000", "تخفیف ۵۰٪ ویژه امروز! لغو۱۱")
        assertTrue("ad muted", nm().activeNotifications.none { it.tag == Notifier.TAG_SMS })

        ClientFixture.receiveSms(502, 502, "BluBank", "رمز پویا: ۱۲۳۴۵۶")
        assertTrue("otp shown", nm().activeNotifications.any { it.tag == Notifier.TAG_SMS })

        nm().cancelAll()
        app.notifier.autoMuteAds = false
        ClientFixture.receiveSms(503, 503, "50004000", "فروش ویژه بهاره لغو۱۱")
        assertTrue("ad shown when off", nm().activeNotifications.any { it.tag == Notifier.TAG_SMS })

        // Left-behind: connect -> unexpected drop -> fires after 15 s grace.
        nm().cancelAll()
        app.setLeftBehindEnabled(true)
        app.setLeftBehindGraceSeconds(15)
        app.onUp("l2cap"); Screens.idle()
        app.onDown("unexpected"); Screens.idle()
        shadowOf(Looper.getMainLooper()).idleFor(Duration.ofSeconds(10))
        assertEquals(0, nm().activeNotifications.count { it.notification.channelId == Notifier.CH_LEFT_BEHIND })
        shadowOf(Looper.getMainLooper()).idleFor(Duration.ofSeconds(6))
        assertEquals(1, nm().activeNotifications.count { it.notification.channelId == Notifier.CH_LEFT_BEHIND })

        // Expected disconnect reasons suppress the alert.
        nm().cancelAll()
        for (reason in listOf("bluetooth off", "unpaired", "pairing")) {
            app.onUp("l2cap"); Screens.idle()
            app.onDown(reason); Screens.idle()
            shadowOf(Looper.getMainLooper()).idleFor(Duration.ofSeconds(20))
            assertEquals("suppressed for $reason", 0, nm().activeNotifications.count { it.notification.channelId == Notifier.CH_LEFT_BEHIND })
        }

        // Airplane mode suppresses the alert.
        app.onUp("l2cap"); Screens.idle()
        app.state.received(T.NET_STATE, JSONObject().put("data", false).put("airplane", true), null)
        app.onDown("unexpected"); Screens.idle()
        shadowOf(Looper.getMainLooper()).idleFor(Duration.ofSeconds(20))
        assertEquals(0, nm().activeNotifications.count { it.notification.channelId == Notifier.CH_LEFT_BEHIND })

        // Reconnect before grace cancels the alert.
        app.onUp("l2cap"); Screens.idle()
        app.onDown("unexpected"); Screens.idle()
        shadowOf(Looper.getMainLooper()).idleFor(Duration.ofSeconds(5))
        app.onUp("l2cap"); Screens.idle()
        shadowOf(Looper.getMainLooper()).idleFor(Duration.ofSeconds(20))
        assertEquals(0, nm().activeNotifications.count { it.notification.channelId == Notifier.CH_LEFT_BEHIND })
    }

    @Test fun ussdShowsIranPresetsSummaryToggleAndVerbatimGenericReply() {
        // Generic non-Iranian SIM: raw generic balance stays verbatim; presets keep LTR isolates.
        val a = ClientFixture.open(UssdActivity::class.java) { putExtra(UssdActivity.EXTRA_CODE, "*100#") }.get()
        assertTrue(has(a, s(R.string.carrier_mci)) && has(a, s(R.string.carrier_irancell)) && has(a, s(R.string.carrier_rightel)))
        assertTrue(rawTexts(a).toString(), rawTexts(a).any { "\u2066*140*11#\u2069" in it })

        // Switch to Iranian SIM via status and send a Persian MCI response.
        app.state.received(T.STATUS, JSONObject().put("defaultSub", 2).put("sims", JSONArray()
            .put(JSONObject().put("slot", 0).put("sub", 2).put("name", "MCI").put("carrier", "IR-MCI").put("signal", 4))), null)
        val field = ClientState::class.java.getDeclaredField("ussdAnswer").apply { isAccessible = true }
        field.set(app.state, ClientState.UssdAnswer(
            "*140*11#", true, "اعتبار شما ۱۲۵٬۰۰۰ ریال است. اعتبار تا ۱۴۰۵/۰۲/۱۵", null,
        ))
        app.changed(); Screens.idle()

        assertTrue(rawTexts(a).toString(), rawTexts(a).any { "\u2066125,000 IRR\u2069" in it })
        assertTrue(rawTexts(a).any { "\u20661405/02/15\u2069" in it })
        tap(a, s(R.string.ussd_show_raw))
        assertTrue(has(a, "اعتبار شما ۱۲۵٬۰۰۰ ریال است"))
        tap(a, s(R.string.ussd_show_summary))
        assertTrue(rawTexts(a).any { "\u2066125,000 IRR\u2069" in it })

        // Switch back to generic carrier and verify non-Iranian balance stays verbatim.
        app.state.received(T.STATUS, JSONObject().put("defaultSub", 2).put("sims", JSONArray()
            .put(JSONObject().put("slot", 0).put("sub", 2).put("name", "Line A").put("carrier", "Carrier A").put("signal", 3))), null)
        field.set(app.state, ClientState.UssdAnswer("*100#", true, "Your balance is 12.50", null))
        app.changed(); Screens.idle()
        assertTrue(has(a, "Your balance is 12.50"))
        assertFalse(has(a, s(R.string.ussd_show_raw)))

        // Tapping Irancell switches preset strip to Irancell codes.
        tap(a, s(R.string.carrier_irancell))
        assertTrue(rawTexts(a).any { "\u2066*141*1#\u2069" in it })

        // All new schedule problem kinds describe cleanly.
        for (kind in listOf(
            Problem.SCHEDULE_BODY_TOO_LONG, Problem.SCHEDULE_IN_PAST, Problem.SCHEDULE_TOO_FAR,
            Problem.SCHEDULE_QUEUE_FULL, Problem.SCHEDULE_EMPTY_RECIPIENT,
        )) {
            assertTrue(kind, a.describe(Problem(kind)).isNotBlank())
        }
    }
}
