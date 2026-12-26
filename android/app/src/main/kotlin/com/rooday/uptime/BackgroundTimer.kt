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

    private class Job(val context: Context, val method: String, val arguments: Any?) {
        override fun toString() = "\"$method\""
    }

    private val main = Handler(Looper.getMainLooper())

    private val queue = BackgroundQueue(
        LIMIT_MS,
        after = { delayMs, task ->
            val runnable = Runnable { task() }
            main.postDelayed(runnable, delayMs)
            val cancel = { main.removeCallbacks(runnable) }
            cancel
        },
        worker = Engine,
    )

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
        queue.add(Job(context.applicationContext, "tap", arguments), onFinished)
    }

    /** Plans what the widget shows for a timer saved without that. [onFinished] as for [tap]. */
    fun planWidget(context: Context, onFinished: () -> Unit) =
        queue.add(Job(context.applicationContext, "planWidget", null), onFinished)

    /** Moves a timer saved by alpha.8 to [TimerStorage]. [onFinished] as for [tap]. */
    fun takeOver(context: Context, onFinished: () -> Unit) =
        queue.add(Job(context.applicationContext, "takeOver", null), onFinished)

    private object Engine : BackgroundQueue.Worker<Job> {
        private var engine: FlutterEngine? = null
        private var channel: TimerChannel? = null

        override fun start(job: Job, run: BackgroundQueue<Job>.Run) {
            val started = FlutterEngine(job.context)
            engine = started
            channel = TimerChannel(
                job.context,
                started.dartExecutor.binaryMessenger,
                onBackgroundReady = run::ready,
                onBackgroundDone = run::done,
            )
            val bundle = FlutterInjector.instance().flutterLoader().findAppBundlePath()
            started.dartExecutor.executeDartEntrypoint(
                DartExecutor.DartEntrypoint(bundle, LIBRARY, ENTRY_POINT)
            )
        }

        override fun send(job: Job) {
            channel?.invoke(job.method, job.arguments)
        }

        override fun stop() {
            channel?.detach()
            channel = null
            engine?.destroy()
            engine = null
        }

        override fun failed(message: String, error: Throwable?) {
            Log.e(TAG, message, error)
        }
    }
}
