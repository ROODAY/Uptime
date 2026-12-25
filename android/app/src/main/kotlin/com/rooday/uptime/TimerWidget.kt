package com.rooday.uptime

import android.app.NotificationManager
import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.os.Build
import android.os.Bundle
import android.os.SystemClock
import android.text.format.DateUtils
import android.util.Log
import android.util.SizeF
import android.view.View
import android.widget.RemoteViews

/** The home screen widget. Shows what Dart planned ([WidgetPlan]) and knows no timer rules. */
class TimerWidget : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        refresh(context)
        val pending = goAsync()
        planIfMissing(context) { pending.finish() }
    }

    override fun onAppWidgetOptionsChanged(
        context: Context,
        manager: AppWidgetManager,
        id: Int,
        options: Bundle,
    ) = refresh(context)

    private enum class Size(val layout: Int, val buttons: Int) {
        SMALL(R.layout.widget_small, 0),
        ONE_BUTTON(R.layout.widget_wide, 1),
        WIDE(R.layout.widget_wide, 3),

        /** Buttons in a row of their own, for large text. */
        TWO_ROWS(R.layout.widget_two_rows, 3),
    }

    companion object {
        private const val TAG = "TimerWidget"

        /** The app rounds the time left up to whole seconds, Android's clock rounds down. */
        private const val ROUND_UP = 999L
        private const val LARGE_TEXT = 1.3f

        /**
         * Draws every widget again. Never throws: the alerts matter more. One at a time, so the
         * last one to draw has read the latest state.
         */
        @Synchronized
        fun refresh(context: Context) {
            try {
                // Null where Android has no widgets.
                val manager: AppWidgetManager? = AppWidgetManager.getInstance(context)
                val ids = manager?.getAppWidgetIds(component(context)) ?: return
                if (ids.isEmpty()) return
                val state = TimerStorage.read(context)
                val frame = state?.widget?.at(System.currentTimeMillis(), state.handledMs)
                for (id in ids) {
                    val options = manager.getAppWidgetOptions(id)
                    manager.updateAppWidget(id, views(context, state, frame, options))
                }
            } catch (e: Exception) {
                Log.e(TAG, "Could not draw the widget", e)
            }
        }

        /** For a timer saved by a version without a widget. */
        fun planIfMissing(context: Context, onFinished: () -> Unit) {
            val state = TimerStorage.read(context)
            if (state?.session == null || state.widget != null) {
                onFinished()
            } else {
                BackgroundTimer.planWidget(context, onFinished)
            }
        }

        /** Whether the launcher lets an app offer its widget. */
        fun canAdd(context: Context): Boolean =
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                AppWidgetManager.getInstance(context)?.isRequestPinAppWidgetSupported == true

        /** The launcher asks the user. */
        fun add(context: Context) {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
            AppWidgetManager.getInstance(context)
                ?.requestPinAppWidget(component(context), null, null)
        }

        private fun component(context: Context) = ComponentName(context, TimerWidget::class.java)

        private fun views(
            context: Context,
            state: TimerState?,
            frame: WidgetFrame?,
            options: Bundle,
        ): RemoteViews {
            val largeText = context.resources.configuration.fontScale >= LARGE_TEXT
            // The smallest width and height in dp for each. Android takes the closest that fits.
            val sizes = buildList {
                add(Size.SMALL to (100 to 40))
                add(Size.ONE_BUTTON to (220 to 40))
                // One button fits beside the time, unless the text is large.
                if (largeText || (frame != null && frame.buttons.size > 1)) {
                    add(Size.TWO_ROWS to (250 to 84))
                }
                if (!largeText) {
                    add(Size.WIDE to (320 to 40))
                    add(Size.WIDE to (320 to 84))
                }
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                return RemoteViews(
                    sizes.associate { (size, least) ->
                        SizeF(least.first.toFloat(), least.second.toFloat()) to
                            views(context, state, frame, size)
                    }
                )
            }
            // As held upright.
            val width = options.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH)
            val height = options.getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT)
            val size = sizes.lastOrNull { (_, least) ->
                width >= least.first && height >= least.second
            }
            return views(context, state, frame, size?.first ?: Size.SMALL)
        }

        private fun views(
            context: Context,
            state: TimerState?,
            frame: WidgetFrame?,
            size: Size,
        ): RemoteViews {
            val views = RemoteViews(context.packageName, size.layout)
            views.setOnClickPendingIntent(R.id.widget, AlertNotifier.contentIntent(context))
            views.setInt(
                R.id.widget,
                "setBackgroundResource",
                if (frame?.state == "over") R.drawable.widget_over else R.drawable.widget_background,
            )
            views.setImageViewResource(R.id.icon, AlertNotifier.iconFor(frame?.icon ?: "sit"))
            if (frame == null) {
                showIdle(context, views, state, size)
            } else {
                views.setTextViewText(
                    R.id.title, if (size == Size.SMALL) frame.shortTitle else frame.title,
                )
                showTime(context, views, frame)
                showButtons(views, frame.buttons.take(size.buttons)) { i, button ->
                    AlertNotifier.tapIntent(
                        context, WIDGET_REQUEST + i, button.id, frame.control, frame.endsAtMs ?: 0L,
                        fromWidget = true,
                    )
                }
            }
            return views
        }

        /** No timer, or none that has been planned for the widget yet. */
        private fun showIdle(context: Context, views: RemoteViews, state: TimerState?, size: Size) {
            val ready = state?.session == null
            views.setTextViewText(R.id.title, context.getString(R.string.widget_title))
            showText(views, if (ready) context.getString(R.string.widget_ready) else "")
            val start = AlertButton("start", context.getString(R.string.widget_start))
            showButtons(views, if (ready) listOf(start).take(size.buttons) else listOf()) {
                    i, button ->
                // Only the app can ask for notifications. A receiver may not open it, so this is
                // decided here and not on the tap.
                if (state == null || !notificationsAllowed(context)) {
                    AlertNotifier.contentIntent(context)
                } else {
                    AlertNotifier.tapIntent(context, WIDGET_REQUEST + i, button.id, "none", 0L, true)
                }
            }
        }

        private fun showTime(context: Context, views: RemoteViews, frame: WidgetFrame) {
            val ends = frame.endsAtMs
            if (ends == null) {
                val left = frame.leftMs ?: 0L
                val time = DateUtils.formatElapsedTime(
                    if (left > 0) (left + ROUND_UP) / 1000 else -left / 1000
                )
                showText(views, if (left < 0) context.getString(R.string.widget_over, time) else time)
                return
            }
            views.setViewVisibility(R.id.still, View.GONE)
            views.setViewVisibility(R.id.time, View.VISIBLE)
            views.setChronometerCountDown(R.id.time, frame.state == "running")
            views.setChronometer(
                R.id.time,
                SystemClock.elapsedRealtime() + ends - System.currentTimeMillis() +
                    if (frame.state == "running") ROUND_UP else 0L,
                if (frame.state == "over") context.getString(R.string.widget_over) else null,
                true,
            )
        }

        private fun showText(views: RemoteViews, text: String) {
            views.setViewVisibility(R.id.time, View.GONE)
            views.setChronometer(R.id.time, 0L, null, false)
            views.setViewVisibility(R.id.still, View.VISIBLE)
            views.setTextViewText(R.id.still, text)
        }

        private fun showButtons(
            views: RemoteViews,
            buttons: List<AlertButton>,
            intent: (Int, AlertButton) -> PendingIntent,
        ) {
            val ids = listOf(R.id.button1, R.id.button2, R.id.button3)
            ids.forEachIndexed { i, id ->
                val button = buttons.getOrNull(i)
                views.setViewVisibility(id, if (button == null) View.GONE else View.VISIBLE)
                if (button != null) {
                    views.setTextViewText(id, button.label)
                    views.setOnClickPendingIntent(id, intent(i, button))
                }
            }
        }

        private fun notificationsAllowed(context: Context) =
            (context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager)
                .areNotificationsEnabled()

        /** Alerts use 10 to 12. */
        private const val WIDGET_REQUEST = 20
    }
}
