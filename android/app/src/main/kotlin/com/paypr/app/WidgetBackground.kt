package com.paypr.app

import android.appwidget.AppWidgetManager
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.os.Handler
import android.os.Looper
import androidx.work.CoroutineWorker
import androidx.work.BackoffPolicy
import androidx.work.ExistingWorkPolicy
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import androidx.work.workDataOf
import es.antonborri.home_widget.HomeWidgetPlugin
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import java.util.Calendar
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.TimeoutCancellationException
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import org.json.JSONObject
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

internal object WidgetBackground {
    const val channel = "paypr/widget_background"
    private const val contextKey = "widget_background_context"
    private const val dueKey = "recurring_due"
    private const val deadlineKey = "scheduled_deadline"
    private const val immediate = "paypr.widget.refresh"
    private const val periodicWork = "paypr.notifications.periodic"
    val execution = Mutex()

    private fun prefs(context: Context) =
        context.getSharedPreferences("paypr_widget_schedule", Context.MODE_PRIVATE)

    fun scope(context: Context): String? =
        HomeWidgetPlugin.getData(context).getString(contextKey, null)

    fun due(context: Context): Long = prefs(context).getLong(dueKey, 0L)

    fun isInstalled(context: Context): Boolean =
        AppWidgetManager.getInstance(context)
            .getAppWidgetIds(ComponentName(context, PayprWidgetProvider::class.java))
            .isNotEmpty()

    private fun isExpense(scope: String?) =
        scope?.let { runCatching { JSONObject(it).optBoolean("expense") }.getOrDefault(false) } == true

    @Synchronized
    fun configure(context: Context, due: Long?, refresh: Boolean = false) {
        prefs(context).edit().putLong(dueKey, due ?: 0L).apply()
        reschedule(context)
        if (refresh) refreshWidget(context)
    }

    fun refreshWidget(context: Context) {
        if (!isExpense(scope(context)) || !isInstalled(context)) return
        val recurring = due(context)
        if (recurring in 1L..System.currentTimeMillis()) return
        WorkManager.getInstance(context).enqueueUniqueWork(
            immediate,
            ExistingWorkPolicy.KEEP,
            OneTimeWorkRequestBuilder<WidgetBackgroundWorker>()
                .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 15, TimeUnit.MINUTES)
                .build(),
        )
    }

    @Synchronized
    fun finish(context: Context, reply: Map<*, *>, running: Long, startingDue: Long) {
        if (scope(context) == reply["context"] && due(context) == startingDue) {
            val next = (reply["due"] as? Number)?.toLong()
            prefs(context).edit().putLong(dueKey, next ?: 0L).apply()
        }
        reschedule(context, running)
    }

    @Synchronized
    fun reschedule(context: Context, running: Long = 0L, clockChanged: Boolean = false) {
        val prefs = prefs(context)
        val previous = prefs.getLong(deadlineKey, 0L)
        val next = if (isExpense(scope(context))) {
            val recurring = prefs.getLong(dueKey, 0L).takeIf { it > 0 }
            val midnight = if (isInstalled(context)) nextMidnight() else null
            listOfNotNull(recurring, midnight).minOrNull()
        } else {
            null
        }
        WorkManager.getInstance(context).cancelUniqueWork(periodicWork)
        if (next == null && previous == 0L) return
        val manager = WorkManager.getInstance(context)
        if (next != null && next != running) {
            val delay = (next - System.currentTimeMillis()).coerceAtLeast(0)
            manager.enqueueUniqueWork(
                workName(next),
                if (clockChanged) ExistingWorkPolicy.REPLACE else ExistingWorkPolicy.KEEP,
                OneTimeWorkRequestBuilder<WidgetBackgroundWorker>()
                    .setInitialDelay(delay, TimeUnit.MILLISECONDS)
                    .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 15, TimeUnit.MINUTES)
                    .setInputData(workDataOf(deadlineKey to next))
                    .build(),
            )
        }
        if (previous != 0L && previous != next && previous != running) {
            manager.cancelUniqueWork(workName(previous))
        }
        prefs.edit().putLong(deadlineKey, next ?: 0L).apply()
    }

    private fun nextMidnight(): Long = Calendar.getInstance().apply {
        add(Calendar.DAY_OF_MONTH, 1)
        set(Calendar.HOUR_OF_DAY, 0)
        set(Calendar.MINUTE, 0)
        set(Calendar.SECOND, 0)
        set(Calendar.MILLISECOND, 0)
    }.timeInMillis

    fun deadline(worker: WorkerParameters) = worker.inputData.getLong(deadlineKey, 0L)

    private fun workName(deadline: Long) = "paypr.widget.scheduled.$deadline"
}

class WidgetClockReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        WidgetBackground.reschedule(context, clockChanged = true)
        WidgetBackground.refreshWidget(context)
    }
}

class WidgetBackgroundWorker(context: Context, params: WorkerParameters) :
    CoroutineWorker(context, params) {
    private val deadline = WidgetBackground.deadline(params)
    private val preparationId = NotificationAlarms.preparationId(params.inputData)

    override suspend fun doWork(): Result = WidgetBackground.execution.withLock {
        if (preparationId >= 0) {
            return@withLock try {
                withContext(Dispatchers.Main) { runFlutter(false) }
                Result.success()
            } catch (_: TimeoutCancellationException) {
                Result.retry()
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (error: Exception) {
                android.util.Log.w("PayprNotifications", "Summary preparation failed", error)
                Result.retry()
            }
        }
        runRefresh()
    }

    private suspend fun runRefresh(): Result {
        if (WidgetBackground.scope(applicationContext) == null) return Result.success()
        val installed = WidgetBackground.isInstalled(applicationContext)
        val startingDue = WidgetBackground.due(applicationContext)
        if (!installed && startingDue !in 1L..System.currentTimeMillis()) {
            WidgetBackground.reschedule(applicationContext, deadline)
            return Result.success()
        }
        return try {
            val reply = withContext(Dispatchers.Main) { runFlutter(installed) }
            WidgetBackground.finish(applicationContext, reply, deadline, startingDue)
            Result.success()
        } catch (_: TimeoutCancellationException) {
            Result.retry()
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Exception) {
            android.util.Log.w("PayprWidget", "Background refresh failed", error)
            Result.retry()
        }
    }

    private suspend fun runFlutter(installed: Boolean): Map<*, *> {
        var engine: FlutterEngine? = null
        try {
            return withTimeout(25_000) {
                suspendCancellableCoroutine { continuation ->
                    val loader = FlutterInjector.instance().flutterLoader()
                    loader.startInitialization(applicationContext)
                    loader.ensureInitializationCompleteAsync(
                        applicationContext, null, Handler(Looper.getMainLooper()),
                    ) {
                        if (!continuation.isActive) return@ensureInitializationCompleteAsync
                        try {
                            val flutter = FlutterEngine(applicationContext)
                            engine = flutter
                            NotificationAlarms.bind(applicationContext, flutter.dartExecutor.binaryMessenger)
                            val channel = MethodChannel(
                                flutter.dartExecutor.binaryMessenger, WidgetBackground.channel,
                            )
                            channel.setMethodCallHandler { call, result ->
                                if (call.method != "ready") {
                                    result.notImplemented()
                                    return@setMethodCallHandler
                                }
                                result.success(null)
                                val method = if (preparationId >= 0) "prepareNotification" else "run"
                                val argument = if (preparationId >= 0) preparationId else installed
                                channel.invokeMethod(method, argument, object : MethodChannel.Result {
                                    override fun success(value: Any?) {
                                        if (!continuation.isActive) return
                                        val reply = value as? Map<*, *>
                                        if (reply != null) continuation.resume(reply)
                                        else continuation.resumeWithException(IllegalStateException("No refresh result"))
                                    }

                                    override fun error(code: String, message: String?, details: Any?) {
                                        if (continuation.isActive) {
                                            continuation.resumeWithException(IllegalStateException(code))
                                        }
                                    }

                                    override fun notImplemented() = error("unavailable", null, null)
                                })
                            }
                            flutter.dartExecutor.executeDartEntrypoint(
                                DartExecutor.DartEntrypoint(loader.findAppBundlePath(), "widgetBackgroundMain"),
                            )
                        } catch (error: Exception) {
                            if (continuation.isActive) continuation.resumeWithException(error)
                        }
                    }
                }
            }
        } finally {
            engine?.destroy()
        }
    }
}
