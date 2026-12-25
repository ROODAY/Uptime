package com.rooday.uptime

import android.util.Log
import com.google.android.play.core.review.ReviewManagerFactory
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    private var timerChannel: TimerChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        AlertNotifier.createChannels(applicationContext)
        timerChannel = TimerChannel(
            applicationContext,
            flutterEngine.dartExecutor.binaryMessenger,
            openPage = { startActivity(it) },
            askForRating = ::askForRating,
        )
    }

    /** Play decides whether its card appears, and doesn't say. */
    private fun askForRating() {
        val manager = ReviewManagerFactory.create(this)
        manager.requestReviewFlow().addOnCompleteListener { request ->
            if (!request.isSuccessful) {
                Log.w("MainActivity", "Play has no rating card to show", request.exception)
            } else if (!isFinishing && !isDestroyed) {
                SwitchCount.markAsked(applicationContext)
                manager.launchReviewFlow(this, request.result)
            }
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        timerChannel?.detach()
        timerChannel = null
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
