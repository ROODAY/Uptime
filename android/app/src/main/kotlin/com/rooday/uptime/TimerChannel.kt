package com.rooday.uptime

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * One engine's end of the timer channel; the other is lib/android_timer.dart. The app's
 * engine and the background one each have their own. Used on the main thread only.
 */
class TimerChannel(
    private val context: Context,
    messenger: BinaryMessenger,
    private val onBackgroundReady: () -> Unit = {},
    private val onBackgroundDone: () -> Unit = {},
    private val openPage: (Intent) -> Unit = {},
    private val askForRating: () -> Unit = {},
) : MethodChannel.MethodCallHandler {
    private val channel = MethodChannel(messenger, "com.rooday.uptime/timer")

    init {
        channel.setMethodCallHandler(this)
        attached.add(this)
    }

    fun detach() {
        attached.remove(this)
        channel.setMethodCallHandler(null)
    }

    fun invoke(method: String, arguments: Any?) = channel.invokeMethod(method, arguments)

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val answer = try {
            when (call.method) {
                "load" -> load()
                "commit" -> commit(call)
                "saveWidgetPlan" -> {
                    TimerStorage.saveWidgetPlan(
                        context, call.argument<Number>("base")!!.toInt(),
                        call.argument<String>("widget")!!,
                    )
                    TimerWidget.refresh(context)
                    null
                }
                "canAddWidget" -> TimerWidget.canAdd(context)
                "addWidget" -> {
                    TimerWidget.add(context)
                    null
                }
                "repair" -> {
                    AlertChain.repair(context, showMissed = false)
                    TimerWidget.planIfMissing(context) {}
                    null
                }
                "showTest" -> AlertNotifier.showTest(
                    context, call.argument<String>("title")!!, call.argument<String>("body")!!,
                )
                "hasExactAlarmSetting" -> Build.VERSION.SDK_INT >= Build.VERSION_CODES.S
                "openExactAlarmSetting" -> {
                    openExactAlarmSetting()
                    null
                }
                "switches" -> SwitchCount.read(context)
                "addSwitch" -> {
                    SwitchCount.add(context)
                    null
                }
                "askForRating" -> {
                    askForRating()
                    null
                }
                "openListing" -> {
                    openListing()
                    null
                }
                "backgroundReady", "backgroundDone" -> null
                else -> return result.notImplemented()
            }
        } catch (e: Exception) {
            Log.e(TAG, "${call.method} failed", e)
            return result.error("failed", e.toString(), null)
        }
        result.success(answer)
        when (call.method) {
            "commit" -> if (answer != null) tellOthers()
            "backgroundReady" -> onBackgroundReady()
            "backgroundDone" -> onBackgroundDone()
        }
    }

    private fun load(): Map<String, Any?> {
        val state = TimerStorage.read(context)
        return mapOf(
            "exists" to (state != null),
            "revision" to (state?.revision ?: 0),
            "session" to state?.session,
        )
    }

    private fun commit(call: MethodCall): Int? = AlertChain.commit(
        context,
        base = call.argument<Number>("base")!!.toInt(),
        session = call.argument<String>("session"),
        scheduleJson = call.argument<String>("schedule")!!,
        plannedMs = call.argument<Number>("plannedMs")!!.toLong(),
        clearShown = call.argument<Boolean>("clearShown")!!,
        show = call.argument<String>("show")?.let { TimerStorage.parseAlert(it) },
        widgetJson = call.argument<String>("widget"),
    )

    /** Android's page for this app. Before Android 12 there is none. */
    private fun openExactAlarmSetting() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return
        openPage(
            Intent(
                Settings.ACTION_REQUEST_SCHEDULE_EXACT_ALARM,
                Uri.fromParts("package", context.packageName, null),
            )
        )
    }

    /** Uptime's page in the Play Store app, or in a browser where there is no Play Store. */
    private fun openListing() {
        val id = context.packageName
        try {
            openPage(Intent(Intent.ACTION_VIEW, Uri.parse("market://details?id=$id")))
        } catch (e: ActivityNotFoundException) {
            val page = "https://play.google.com/store/apps/details?id=$id"
            openPage(Intent(Intent.ACTION_VIEW, Uri.parse(page)))
        }
    }

    private fun tellOthers() {
        for (other in attached) if (other !== this) other.invoke("changed", null)
    }

    private companion object {
        const val TAG = "TimerChannel"
        val attached = mutableSetOf<TimerChannel>()
    }
}
