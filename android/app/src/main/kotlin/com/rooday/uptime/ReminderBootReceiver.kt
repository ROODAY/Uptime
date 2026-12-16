package com.rooday.uptime

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log
import com.dexterous.flutterlocalnotifications.ScheduledNotificationBootReceiver
import java.time.Instant
import java.time.LocalDateTime
import java.time.ZoneId
import java.time.ZonedDateTime
import org.json.JSONArray
import org.json.JSONObject

/**
 * Re-registers reminders after a restart or an app update.
 *
 * Android forgets all alarms on reboot. flutter_local_notifications can restore them from
 * its saved list, but it also re-registers entries whose time has already passed, and
 * Android then fires those all at once. This receiver first trims the saved list so that
 * time missed while the phone was off produces at most one alert, then hands over to the
 * plugin's own boot receiver.
 *
 * This relies on plugin internals (preferences file and key `scheduled_notifications`,
 * fields `scheduledDateTime`, `timeZoneName` and `channelId`), checked against
 * flutter_local_notifications 19.5.0. The version is pinned in pubspec.yaml for that
 * reason; re-check these names before upgrading.
 */
class ReminderBootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action !in handledActions) return

        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val saved = prefs.getString(PREFS_KEY, null) ?: return

        try {
            val entries = JSONArray(saved)
            val candidates = (0 until entries.length()).map { i ->
                val entry = entries.optJSONObject(i)
                ReminderCandidate(
                    index = i,
                    at = entry?.let { readInstant(it) },
                    isSwitch = entry?.optString(FIELD_CHANNEL_ID) == CHANNEL_SWITCH,
                )
            }
            val keep = indicesToKeep(candidates, Instant.now())
            val trimmed = JSONArray()
            for (i in 0 until entries.length()) {
                if (i in keep) trimmed.put(entries.get(i))
            }
            prefs.edit().putString(PREFS_KEY, trimmed.toString()).commit()
        } catch (e: Exception) {
            // Opening the app reschedules everything, so losing the list is safe.
            Log.e(TAG, "Could not read saved reminders; clearing them", e)
            prefs.edit().remove(PREFS_KEY).commit()
            return
        }

        ScheduledNotificationBootReceiver().onReceive(context, intent)
    }

    private fun readInstant(entry: JSONObject): Instant? = try {
        ZonedDateTime.of(
            LocalDateTime.parse(entry.getString(FIELD_DATE_TIME)),
            ZoneId.of(entry.getString(FIELD_ZONE)),
        ).toInstant()
    } catch (e: Exception) {
        null
    }

    companion object {
        private const val TAG = "ReminderBootReceiver"
        private const val PREFS_NAME = "scheduled_notifications"
        private const val PREFS_KEY = "scheduled_notifications"
        private const val FIELD_DATE_TIME = "scheduledDateTime"
        private const val FIELD_ZONE = "timeZoneName"
        private const val FIELD_CHANNEL_ID = "channelId"
        private const val CHANNEL_SWITCH = "phase_switch"

        private val handledActions = setOf(
            Intent.ACTION_BOOT_COMPLETED,
            Intent.ACTION_MY_PACKAGE_REPLACED,
            "android.intent.action.QUICKBOOT_POWERON",
            "com.htc.intent.action.QUICKBOOT_POWERON",
        )
    }
}

/** One saved reminder; [at] is null when its date or zone could not be read. */
internal data class ReminderCandidate(val index: Int, val at: Instant?, val isSwitch: Boolean)

/**
 * Picks which saved reminders to keep: every one still in the future, plus the most
 * recent past switch alert, so a missed switch is announced once. Unreadable entries
 * are dropped.
 */
internal fun indicesToKeep(candidates: List<ReminderCandidate>, now: Instant): Set<Int> {
    val readable = candidates.filter { it.at != null }
    val upcoming = readable.filter { it.at!! > now }
    val latestMissedSwitch = readable
        .filter { it.at!! <= now && it.isSwitch }
        .maxByOrNull { it.at!! }
    return (upcoming + listOfNotNull(latestMissedSwitch)).map { it.index }.toSet()
}
