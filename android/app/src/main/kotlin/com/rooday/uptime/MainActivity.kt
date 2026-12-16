package com.rooday.uptime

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
        )
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        timerChannel?.detach()
        timerChannel = null
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
