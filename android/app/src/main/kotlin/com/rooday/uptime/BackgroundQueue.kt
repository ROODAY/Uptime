package com.rooday.uptime

// Plain Kotlin on purpose (no Android or Flutter types), so JUnit can test it.

/**
 * Gives jobs to a [Worker] one at a time. Each job is finished exactly once: when the worker
 * is done with it, when the worker can't start, or [limitMs] after it was added, whether or
 * not its turn has come. Used on one thread only.
 *
 * [after] runs a task later, and returns what cancels it.
 */
class BackgroundQueue<T>(
    private val limitMs: Long,
    private val after: (delayMs: Long, task: () -> Unit) -> (() -> Unit),
    private val worker: Worker<T>,
) {
    interface Worker<T> {
        /** Starts up for [job], then calls [Run.ready]. May throw. */
        fun start(job: T, run: BackgroundQueue<T>.Run)

        /** Does [job], then calls [Run.done]. */
        fun send(job: T)

        /** Also called after a failed [start]. */
        fun stop()

        /** For the log only. */
        fun failed(message: String, error: Throwable?)
    }

    /** What the worker reports, from one start to the next stop. Ignored after that. */
    inner class Run {
        internal var ready = false

        fun ready() {
            if (run !== this) return
            ready = true
            current?.let { worker.send(it.job) }
        }

        fun done() {
            if (run === this) finishCurrent()
        }
    }

    private class Entry<T>(val job: T, val onFinished: () -> Unit) {
        var cancelLimit: () -> Unit = {}
    }

    private val waiting = ArrayDeque<Entry<T>>()
    private var current: Entry<T>? = null
    private var run: Run? = null

    fun add(job: T, onFinished: () -> Unit) {
        val entry = Entry(job, onFinished)
        entry.cancelLimit = after(limitMs) { expired(entry) }
        waiting.add(entry)
        next()
    }

    /** Starts the next job, or stops the worker if there is none. */
    private fun next() {
        if (current != null) return
        val entry = waiting.removeFirstOrNull() ?: return stop()
        current = entry
        val running = run
        if (running != null) {
            if (running.ready) worker.send(entry.job)
            return
        }
        val started = Run()
        run = started
        try {
            worker.start(entry.job, started)
        } catch (e: Throwable) { // Also an Error, when a native library doesn't load.
            worker.failed("Could not start Dart in the background", e)
            stop()
            finishCurrent()
        }
    }

    private fun expired(entry: Entry<T>) {
        if (entry === current) {
            worker.failed("Dart did not finish ${entry.job} in time", null)
            stop()
            finishCurrent()
        } else if (waiting.remove(entry)) {
            worker.failed("No time left for ${entry.job}", null)
            entry.onFinished()
        }
    }

    private fun finishCurrent() {
        val entry = current ?: return
        current = null
        entry.cancelLimit()
        entry.onFinished()
        // Later, as the worker can't be stopped while it is calling this.
        after(0) { next() }
    }

    private fun stop() {
        if (run == null) return
        run = null
        worker.stop()
    }
}
