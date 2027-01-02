package com.bostrot.weft.work

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import androidx.work.Worker
import androidx.work.WorkerParameters

/// Goes on with a download after the system ended the app, refused the
/// service or used up its time, once there is the network it needs.
///
/// A job of the system's, so it may run up to ten minutes at a time. With the
/// app's own engine still there it only keeps the process awake for it;
/// without one it starts [LongTaskEngine].
class LongTaskWorker(context: Context, params: WorkerParameters) : Worker(context, params) {
    private val main = Handler(Looper.getMainLooper())

    override fun doWork(): Result {
        val context = applicationContext
        if (!LongTasks.isPending(context) || LongTaskService.instance != null) {
            return Result.success()
        }
        val began = SystemClock.elapsedRealtime()
        active = true
        try {
            main.post {
                // Neither starts a second one of what is there already.
                LongTaskEngine.start(context)
                LongTasks.allowed()
            }
            while (!isStopped && LongTasks.isPending(context)) {
                // The app was opened, and has the service again.
                if (LongTaskService.instance != null) break
                val now = SystemClock.elapsedRealtime()
                if (now - began > RUN_MS) break
                // A server that does not answer is no reason to stay awake.
                if (now - maxOf(began, LongTasks.movedAt) > STILL_MS) break
                Thread.sleep(1000)
            }
        } catch (e: InterruptedException) {
            // Stopped: the network it needs is gone, or its time is over.
        } finally {
            active = false
            val again = isStopped || LongTasks.movedAt > began
            main.post { LongTasks.runEnded(context, again) }
        }
        return Result.success()
    }

    companion object {
        private const val RUN_MS = 9 * 60 * 1000L
        private const val STILL_MS = 90 * 1000L

        /// Whether one runs now, and so keeps the process up.
        @Volatile
        var active = false
            private set
    }
}
