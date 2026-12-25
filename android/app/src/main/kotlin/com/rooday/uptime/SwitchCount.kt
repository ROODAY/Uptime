package com.rooday.uptime

import android.content.Context

/**
 * How many times the user has switched, since when, and when Play was last asked for its
 * rating card. Only lib/rating.dart reads it, to choose when to ask. Never leaves the device.
 */
object SwitchCount {
    private const val FILE = "uptime_switches"
    private const val KEY_COUNT = "count"
    private const val KEY_FIRST = "firstMs"
    private const val KEY_ASKED = "askedMs"

    @Synchronized
    fun add(context: Context, nowMs: Long = System.currentTimeMillis()) {
        val prefs = prefs(context)
        val edit = prefs.edit().putInt(KEY_COUNT, prefs.getInt(KEY_COUNT, 0) + 1)
        if (!prefs.contains(KEY_FIRST)) edit.putLong(KEY_FIRST, nowMs)
        edit.apply()
    }

    fun markAsked(context: Context, nowMs: Long = System.currentTimeMillis()) =
        prefs(context).edit().putLong(KEY_ASKED, nowMs).apply()

    fun read(context: Context): Map<String, Any?> {
        val prefs = prefs(context)
        return mapOf(
            "count" to prefs.getInt(KEY_COUNT, 0),
            "firstMs" to if (prefs.contains(KEY_FIRST)) prefs.getLong(KEY_FIRST, 0) else null,
            "askedMs" to if (prefs.contains(KEY_ASKED)) prefs.getLong(KEY_ASKED, 0) else null,
        )
    }

    private fun prefs(context: Context) = context.getSharedPreferences(FILE, Context.MODE_PRIVATE)
}
