package com.rooday.uptime

import org.junit.Assert.assertEquals
import org.junit.Test

class BackgroundQueueTest {
    private class Timer(val atMs: Long, val task: () -> Unit)

    private var now = 0L
    private val timers = mutableListOf<Timer>()
    private val log = mutableListOf<String>()
    private val runs = mutableListOf<BackgroundQueue<String>.Run>()
    private var startFails = false

    private val queue = BackgroundQueue(
        limitMs = 9_000,
        after = { delayMs, task ->
            val timer = Timer(now + delayMs, task)
            timers.add(timer)
            val cancel: () -> Unit = { timers.remove(timer) }
            cancel
        },
        worker = object : BackgroundQueue.Worker<String> {
            override fun start(job: String, run: BackgroundQueue<String>.Run) {
                log.add("start")
                if (startFails) throw UnsatisfiedLinkError("no Dart")
                runs.add(run)
            }

            override fun send(job: String) { log.add("send $job") }

            override fun stop() { log.add("stop") }

            override fun failed(message: String, error: Throwable?) = Unit
        },
    )

    private fun add(job: String) = queue.add(job) { log.add("finished $job") }

    private fun advanceTo(ms: Long) {
        while (true) {
            val timer = timers.filter { it.atMs <= ms }.minByOrNull { it.atMs } ?: break
            timers.remove(timer)
            now = timer.atMs
            timer.task()
        }
        now = ms
    }

    private fun expectLog(vararg expected: String) {
        assertEquals(expected.toList(), log)
        log.clear()
    }

    @Test fun `jobs run one at a time in one engine, which then stops`() {
        add("a")
        add("b")
        expectLog("start")
        runs[0].ready()
        expectLog("send a")
        runs[0].done()
        expectLog("finished a")
        advanceTo(1)
        expectLog("send b")
        runs[0].done()
        advanceTo(2)
        expectLog("finished b", "stop")
        assertEquals(0, timers.size)
    }

    @Test fun `a waiting job that runs out of time is finished and never sent`() {
        add("a")
        runs[0].ready()
        advanceTo(8_999)
        add("b")
        runs[0].done()
        add("c")
        expectLog("start", "send a", "finished a", "send b")
        advanceTo(17_998) // b and c were both added at 8,999.
        expectLog()
        advanceTo(17_999)
        expectLog("stop", "finished b", "finished c")
        add("d")
        expectLog("start")
        runs[1].ready()
        runs[1].done()
        expectLog("send d", "finished d")
    }

    @Test fun `the next job starts afresh after the current one runs out of time`() {
        add("a")
        advanceTo(5_000)
        add("b")
        log.clear()
        advanceTo(9_000)
        expectLog("stop", "finished a", "start")
        runs[1].ready()
        runs[1].done()
        expectLog("send b", "finished b")
        advanceTo(60_000)
        expectLog("stop")
    }

    @Test fun `a late answer does not touch the next job`() {
        add("a")
        runs[0].ready()
        advanceTo(5_000)
        add("b")
        advanceTo(9_000)
        log.clear()
        runs[0].ready()
        runs[0].done()
        expectLog()
        runs[1].ready()
        runs[1].done()
        expectLog("send b", "finished b")
    }

    @Test fun `every job is finished when Dart does not start`() {
        startFails = true
        add("a")
        add("b")
        expectLog("start", "stop", "finished a", "start", "stop", "finished b")
        startFails = false
        add("c")
        runs[0].ready()
        expectLog("start", "send c")
        advanceTo(60_000)
        expectLog("stop", "finished c")
    }
}
