package com.rooday.uptime

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor

/**
 * Runs `timerBackgroundMain` (lib/android_timer.dart) in an engine without a screen, for one
 * request at a time, until there are none left. If Dart fails or takes too long, the saved
 * timer and its alarm stay as they were. Used on the main thread only.
 */
object BackgroundTimer {
    private const val TAG = "BackgroundTimer"
    private const val LIBRARY = "package:Uptime/android_timer.dart"
    private const val ENTRY_POINT = "timerBackgroundMain"

    /** Android allows a receiver about 10 seconds. */
    private const val LIMIT_MS = 9_000L

    private class Job(
        val context: Context,
        val method: String,
        val arguments: Any?,
        val onFinished: () -> Unit,
    ) {
        val expire = Runnable { expired(this) }
    }

    private val main = Handler(Looper.getMainLooper())
    private val waiting = ArrayDeque<Job>()
    private var current: Job? = null
    private var engine: FlutterEngine? = null
    private var channel: TimerChannel? = null
    private var ready = false

    /** [onFinished] is always called, at the latest after [LIMIT_MS]. */
    fun tap(
        context: Context,
        action: String?,
        control: String?,
        phaseEndMs: Long,
        atMs: Long,
        onFinished: () -> Unit,
    ) {
        val arguments = mapOf(
            "action" to action, "control" to control, "phaseEndMs" to phaseEndMs, "atMs" to atMs,
        )
        add(Job(context.applicationContext, "tap", arguments, onFinished))
    }

    /** Moves a timer saved by alpha.8 to [TimerStorage]. [onFinished] as for [tap]. */
    fun takeOver(context: Context, onFinished: () -> Unit) =
        add(Job(context.applicationContext, "takeOver", null, onFinished))

    private fun add(job: Job) {
        main.postDelayed(job.expire, LIMIT_MS)
        waiting.add(job)
        next()
    }

    /** Starts the next job, or stops the engine if there is none. */
    private fun next() {
        if (current != null) return
        val job = waiting.removeFirstOrNull() ?: return stopEngine()
        current = job
        if (engine != null) {
            if (ready) send(job)
            return
        }
        try {
            startEngine(job.context)
        } catch (e: Throwable) { // Also an Error, when a native library doesn't load.
            Log.e(TAG, "Could not start Dart in the background", e)
            stopEngine()
            finishCurrent()
        }
    }

    private fun startEngine(context: Context) {
        val started = FlutterEngine(context)
        engine = started
        channel = TimerChannel(
            context,
            started.dartExecutor.binaryMessenger,
            onBackgroundReady = {
                if (engine === started) {
                    ready = true
                    current?.let { send(it) }
                }
            },
            onBackgroundDone = { if (engine === started) finishCurrent() },
        )
        val bundle = FlutterInjector.instance().flutterLoader().findAppBundlePath()
        started.dartExecutor.executeDartEntrypoint(
            DartExecutor.DartEntrypoint(bundle, LIBRARY, ENTRY_POINT)
        )
    }

    private fun send(job: Job) = channel?.invoke(job.method, job.arguments)

    private fun expired(job: Job) {
        if (job !== current) return
        Log.e(TAG, "Dart did not finish \"${job.method}\" in time")
        stopEngine()
        finishCurrent()
    }

    private fun finishCurrent() {
        val job = current ?: return
        current = null
        main.removeCallbacks(job.expire)
        job.onFinished()
        // Later, as the engine can't be destroyed while it is calling this.
        main.post { next() }
    }

    private fun stopEngine() {
        ready = false
        channel?.detach()
        channel = null
        engine?.destroy()
        engine = null
    }
}
