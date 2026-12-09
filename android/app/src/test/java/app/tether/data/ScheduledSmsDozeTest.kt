package app.tether.data

import android.app.AlarmManager
import android.content.Intent
import android.provider.Settings
import app.tether.R
import app.tether.screens.PhoneFixture.app
import app.tether.screens.ScreenRunner
import app.tether.screens.Screens
import app.tether.screens.Screens.has
import app.tether.screens.Screens.started
import app.tether.screens.Screens.tap
import app.tether.ui.SettingsActivity
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.Shadows.shadowOf
import org.robolectric.shadows.ShadowAlarmManager

@RunWith(ScreenRunner::class)
class ScheduledSmsDozeTest {
    @Before fun setUp() {
        app.getSharedPreferences("scheduled_sms", android.content.Context.MODE_PRIVATE).edit().clear().commit()
        ShadowAlarmManager.setCanScheduleExactAlarms(true)
    }

    @After fun tearDown() {
        ShadowAlarmManager.setCanScheduleExactAlarms(true)
    }

    @Test fun fallsBackInDozeWhenExactAlarmsDeniedAndReArmsOnGrant() {
        ShadowAlarmManager.setCanScheduleExactAlarms(false)
        assertTrue(app.scheduled.needsExactAlarmPermission())

        val futureAt = System.currentTimeMillis() + 600_000L
        val item = Scheduled("s1", "+989121234567", "Doze check", futureAt, null)
        app.scheduled.put(item)
        val fallbackMode = app.scheduled.arm()
        assertEquals(ArmMode.INEXACT_FALLBACK, fallbackMode)

        val am = app.getSystemService(AlarmManager::class.java)
        @Suppress("DEPRECATION")
        val scheduled = shadowOf(am).nextScheduledAlarm
        assertNotNull("inexact allow-while-idle alarm still armed", scheduled)
        @Suppress("DEPRECATION")
        assertEquals(AlarmManager.RTC_WAKEUP, scheduled!!.type)

        // User grants "Alarms & reminders" -> ExactAlarmPermissionReceiver upgrades to EXACT
        ShadowAlarmManager.setCanScheduleExactAlarms(true)
        assertFalse(app.scheduled.needsExactAlarmPermission())
        ExactAlarmPermissionReceiver().onReceive(app, Intent(AlarmManager.ACTION_SCHEDULE_EXACT_ALARM_PERMISSION_STATE_CHANGED))
        assertEquals(ArmMode.EXACT, app.scheduled.arm())
    }

    @Test fun settingsShowsExactAlarmPromptWhenDeniedAndLaunchesPermissionIntent() {
        ShadowAlarmManager.setCanScheduleExactAlarms(false)
        val ctrl = Robolectric.buildActivity(SettingsActivity::class.java).setup()
        val act = ctrl.get()
        Screens.idle()

        assertTrue(has(act, act.getString(R.string.ui_exact_alarm_denied_title)))
        assertTrue(has(act, act.getString(R.string.ui_exact_alarm_allow)))

        tap(act, act.getString(R.string.ui_exact_alarm_allow))
        val launched = started()
        assertNotNull(launched)
        assertEquals(Settings.ACTION_REQUEST_SCHEDULE_EXACT_ALARM, launched!!.action)
        ctrl.pause().stop().destroy()
    }
}
