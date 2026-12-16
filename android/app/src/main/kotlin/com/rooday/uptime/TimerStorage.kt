package com.rooday.uptime

import android.content.Context
import android.util.Log
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject

data class TimerState(
    val revision: Int,
    val session: String?,
    val schedule: AlertSchedule?,
    val handledMs: Long,
)

/**
 * The timer as Dart last saved it: one JSON string in the preferences file `uptime_timer`,
 * beside the alarm set for it.
 * [TimerState.session] is opaque here. The schedule is kept as the JSON string Dart wrote
 * and parsed on every read. Every method is synchronized, so a receiver and the method
 * channel can't interleave a read and a write.
 */
object TimerStorage {
    private const val TAG = "TimerStorage"
    // Kept out of backups by name, in res/xml.
    private const val FILE = "uptime_timer"
    private const val KEY = "state"
    private const val KEY_ALARM_AT = "alarmAt"
    private const val KEY_ALARM_EXACT = "alarmExact"

    /** Null if never written or unreadable. Never throws. */
    @Synchronized
    fun read(context: Context): TimerState? = try {
        context.getSharedPreferences(FILE, Context.MODE_PRIVATE).getString(KEY, null)
            ?.let { parseState(it) }
    } catch (e: Exception) {
        Log.e(TAG, "Could not read the saved timer", e)
        null
    }

    /**
     * Null if the stored revision isn't [base] (0 = never written, or unreadable). Otherwise
     * the new revision. [plannedMs], when the schedule was planned, becomes the handled time:
     * an alert that has come due since is still to be shown. Written with commit().
     *
     * @throws IllegalArgumentException if [scheduleJson] isn't a readable schedule
     */
    @Synchronized
    fun commit(
        context: Context,
        base: Int,
        session: String?,
        scheduleJson: String?,
        plannedMs: Long,
    ): Int? {
        if (scheduleJson != null) {
            try {
                parseSchedule(JSONObject(scheduleJson))
            } catch (e: JSONException) {
                throw IllegalArgumentException("Unreadable schedule", e)
            }
        }
        if ((read(context)?.revision ?: 0) != base) return null
        val revision = base + 1
        write(context, revision, session, scheduleJson, plannedMs)
        return revision
    }

    /** False if the stored revision isn't [revision]. */
    @Synchronized
    fun markHandled(context: Context, revision: Int, atMs: Long): Boolean {
        val prefs = context.getSharedPreferences(FILE, Context.MODE_PRIVATE)
        return try {
            val json = JSONObject(prefs.getString(KEY, null) ?: return false)
            if (parseState(json.toString())?.revision != revision) return false
            // The revision matched, so this is not a conflict even if the write fails.
            if (!prefs.edit().putString(KEY, json.put("handledMs", atMs).toString()).commit()) {
                Log.e(TAG, "Could not save that an alert was handled")
            }
            true
        } catch (e: Exception) {
            Log.e(TAG, "Could not mark an alert handled", e)
            false
        }
    }

    /** The alarm [AlertChain] last set, or null. */
    @Synchronized
    fun alarm(context: Context): SetAlarm? = try {
        val prefs = context.getSharedPreferences(FILE, Context.MODE_PRIVATE)
        if (!prefs.contains(KEY_ALARM_AT)) {
            null
        } else {
            SetAlarm(prefs.getLong(KEY_ALARM_AT, 0), prefs.getBoolean(KEY_ALARM_EXACT, false))
        }
    } catch (e: Exception) {
        Log.e(TAG, "Could not read which alarm is set", e)
        null
    }

    @Synchronized
    fun saveAlarm(context: Context, alarm: SetAlarm?) {
        val edit = context.getSharedPreferences(FILE, Context.MODE_PRIVATE).edit()
        if (alarm == null) {
            edit.remove(KEY_ALARM_AT).remove(KEY_ALARM_EXACT)
        } else {
            edit.putLong(KEY_ALARM_AT, alarm.atMs).putBoolean(KEY_ALARM_EXACT, alarm.exact)
        }
        if (!edit.commit()) Log.e(TAG, "Could not save which alarm is set")
    }

    private fun write(
        context: Context,
        revision: Int,
        session: String?,
        scheduleJson: String?,
        handledMs: Long,
    ) {
        val json = JSONObject()
            .put("revision", revision)
            .put("session", session ?: JSONObject.NULL)
            .put("schedule", scheduleJson ?: JSONObject.NULL)
            .put("handledMs", handledMs)
        val saved = context.getSharedPreferences(FILE, Context.MODE_PRIVATE).edit()
            .putString(KEY, json.toString()).commit()
        if (!saved) Log.e(TAG, "Could not save the timer")
    }

    private fun parseState(text: String): TimerState? = try {
        val json = JSONObject(text)
        TimerState(
            revision = json.getInt("revision"),
            session = if (json.isNull("session")) null else json.getString("session"),
            schedule = if (json.isNull("schedule")) {
                null
            } else {
                parseSchedule(JSONObject(json.getString("schedule")))
            },
            handledMs = json.getLong("handledMs"),
        )
    } catch (e: JSONException) {
        Log.e(TAG, "The saved timer is unreadable", e)
        null
    }

    /** Reads what `AlertSchedule.toJson()` in Dart writes. */
    private fun parseSchedule(json: JSONObject) = AlertSchedule(
        once = parseAlerts(json.getJSONArray("once")),
        repeating = parseAlerts(json.getJSONArray("repeat")),
        periodMs = json.getLong("periodMs"),
        phaseEndMoves = json.getBoolean("phaseEndMoves"),
    )

    /** @throws IllegalArgumentException if [text] isn't what `Alert.toJson()` in Dart writes */
    fun parseAlert(text: String): Alert = try {
        parseAlert(JSONObject(text))
    } catch (e: JSONException) {
        throw IllegalArgumentException("Unreadable alert", e)
    }

    private fun parseAlerts(array: JSONArray): List<Alert> =
        (0 until array.length()).map { i -> parseAlert(array.getJSONObject(i)) }

    private fun parseAlert(a: JSONObject): Alert {
        val buttons = a.getJSONArray("actions")
        return Alert(
            atMs = a.getLong("atMs"),
            title = a.getString("title"),
            body = a.getString("body"),
            icon = a.getString("icon"),
            channel = a.getString("channel"),
            clearAfterMs = if (a.isNull("clearAfterMs")) null else a.getLong("clearAfterMs"),
            phaseEndMs = a.getLong("phaseEndMs"),
            control = a.getString("control"),
            unitMs = a.getLong("unitMs"),
            buttons = (0 until buttons.length()).map { j ->
                val b = buttons.getJSONObject(j)
                AlertButton(b.getString("id"), b.getString("label"))
            },
        )
    }
}
