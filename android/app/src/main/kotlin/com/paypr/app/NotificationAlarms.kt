package com.paypr.app

import android.app.AlarmManager
import android.app.ActivityManager
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import android.util.AtomicFile
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.work.ExistingWorkPolicy
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.workDataOf
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.time.Instant
import java.time.LocalDateTime
import java.time.ZoneId
import java.time.temporal.TemporalAdjusters
import java.io.File
import java.io.FileNotFoundException
import java.util.concurrent.TimeUnit
import org.json.JSONObject
import org.json.JSONArray

// All entry points run on the main looper, including the headless engine channel.
internal object NotificationAlarms {
    private const val channel = "paypr/notification_alarms"
    private const val wake = "com.paypr.app.NOTIFICATION_WAKE"
    private const val open = "com.paypr.app.OPEN_NOTIFICATION"
    private const val prepareKey = "notification_prepare"
    private const val testId = 0
    private const val minute = 60_000L
    private const val freshness = 6 * 60 * minute
    private var armedAt: Long? = null
    private var armedExact = false

    private fun prefs(context: Context) =
        context.getSharedPreferences("paypr_notification_alarms", Context.MODE_PRIVATE)

    private fun planFile(context: Context) =
        AtomicFile(File(context.noBackupFilesDir, "notification-plans.json"))

    private fun plans(context: Context): JSONObject {
        return try {
            JSONObject(String(planFile(context).readFully(), Charsets.UTF_8))
        } catch (_: FileNotFoundException) {
            // Migrate installs created before plans were isolated from Android Backup.
            JSONObject(prefs(context).getString("plans", "{}") ?: "{}")
        }
    }

    private fun save(context: Context, plans: JSONObject) {
        val file = planFile(context)
        val stream = file.startWrite()
        try {
            stream.write(plans.toString().toByteArray(Charsets.UTF_8))
            file.finishWrite(stream)
            if (prefs(context).contains("plans")) prefs(context).edit().remove("plans").apply()
        } catch (error: Exception) {
            file.failWrite(stream)
            throw error
        }
    }

    private fun JSONObject.entries() = keys().asSequence().toList()
        .map { it to getJSONObject(it) }

    private fun zone() = ZoneId.systemDefault()
    private fun wallTime(epoch: Long) = Instant.ofEpochMilli(epoch).atZone(zone()).toLocalDateTime()
    private fun millis(wall: String) = LocalDateTime.parse(wall).atZone(zone()).toInstant().toEpochMilli()
    private fun target(plan: JSONObject) = if (plan.optBoolean("absolute")) plan.getLong("epoch")
        else millis(plan.getString("wall"))

    private fun alarm(context: Context) = context.getSystemService(AlarmManager::class.java)
    private fun exact(context: Context) =
        Build.VERSION.SDK_INT < Build.VERSION_CODES.S || alarm(context).canScheduleExactAlarms()

    private fun ensureChannels(context: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = context.getSystemService(NotificationManager::class.java)
        manager.createNotificationChannels(listOf(
            NotificationChannel("paypr_reminders", "Expense & Due Reminders", NotificationManager.IMPORTANCE_HIGH)
                .apply { description = "Daily expense, recurring transaction, and ledger due reminders." },
            NotificationChannel("paypr_summaries", "Financial Summaries", NotificationManager.IMPORTANCE_DEFAULT)
                .apply { description = "Weekly and monthly spending and ledger summaries." },
            NotificationChannel("paypr_alerts", "Budget Alerts", NotificationManager.IMPORTANCE_HIGH)
                .apply { description = "Alerts when spending approaches or exceeds a budget limit." },
        ))
    }

    private fun wakeIntent(context: Context, request: Int) = PendingIntent.getBroadcast(
        context, request, Intent(context, NotificationAlarmReceiver::class.java).setAction(wake),
        PendingIntent.FLAG_IMMUTABLE,
    )

    private fun arm(context: Context, plans: JSONObject, force: Boolean = false) {
        val next = plans.entries().map { it.second }.filter { !it.optBoolean("completed") }
            .minOfOrNull(::target)
        val canExact = exact(context)
        if (!force && armedAt == next && armedExact == canExact) return
        armedAt = next
        armedExact = canExact
        val manager = alarm(context)
        val exactIntent = wakeIntent(context, 1)
        val backupIntent = wakeIntent(context, 2)
        manager.cancel(exactIntent)
        manager.cancel(backupIntent)
        if (next == null) return
        // Keep an inexact backup even when exact access is granted. Android
        // removes exact PendingIntents when the user revokes that access.
        manager.setAndAllowWhileIdle(
            AlarmManager.RTC_WAKEUP, if (canExact) next + 2 * minute else next, backupIntent,
        )
        if (canExact) {
            try {
                manager.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, next, exactIntent)
            } catch (_: SecurityException) {
                armedExact = false
                manager.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, next, backupIntent)
            }
        }
    }

    private fun prepare(context: Context, plan: JSONObject) {
        if (plan.optString("channel") != "paypr_summaries") return
        val at = target(plan)
        val now = System.currentTimeMillis()
        if (at <= now || (plan.optString("cacheWall") == plan.getString("wall") &&
                plan.optLong("calculatedAt") in (at - 60 * minute)..now)) return
        val id = plan.getInt("id")
        runCatching {
            WorkManager.getInstance(context).enqueueUniqueWork(
                "paypr.notification.prepare.$id",
                ExistingWorkPolicy.REPLACE,
                OneTimeWorkRequestBuilder<WidgetBackgroundWorker>()
                    .setInitialDelay((at - 20 * minute - now).coerceAtLeast(0), TimeUnit.MILLISECONDS)
                    .setInputData(workDataOf(prepareKey to id))
                    .build(),
            )
        }.onFailure { android.util.Log.w("PayprNotifications", "Summary preparation unavailable") }
    }

    fun preparationId(data: androidx.work.Data) = data.getInt(prepareKey, -1)

    private fun cancel(context: Context, plans: JSONObject, key: String) {
        val removed = plans.optJSONObject(key)
        plans.remove(key)
        NotificationManagerCompat.from(context).cancel(key.toInt())
        if (removed?.optString("channel") == "paypr_summaries") {
            runCatching { WorkManager.getInstance(context).cancelUniqueWork("paypr.notification.prepare.$key") }
        }
    }

    fun restore(context: Context, clockChanged: Boolean = false) {
        ensureChannels(context)
        val plans = plans(context)
        val now = wallTime(System.currentTimeMillis())
        var changed = false
        for ((key, plan) in plans.entries()) {
            val repeat = plan.optString("repeat")
            if (repeat.startsWith("recurring_") && plan.optString("rule").startsWith("recurring:")) {
                // Only Drift knows the original occurrence time. Rebuild on reconciliation.
                cancel(context, plans, key)
                changed = true
                continue
            }
            if (repeat == "monthly") {
                val time = LocalDateTime.parse(plan.getString("wall")).toLocalTime()
                val end = now.with(TemporalAdjusters.lastDayOfMonth())
                    .with(time)
                val next = if (end.isAfter(now)) end
                    else end.plusMonths(1).with(TemporalAdjusters.lastDayOfMonth())
                plan.put("wall", next.toString())
                plan.put("repeat", "month_end")
                plan.put("rule", "month_end:${time.hour}:${time.minute}")
                plan.put("window", TimeUnit.DAYS.toMillis(32))
                plan.remove("cacheWall")
                prepare(context, plan)
                changed = true
            } else if (clockChanged && plan.optString("channel") == "paypr_summaries") {
                plan.remove("cacheWall")
                prepare(context, plan)
                changed = true
            }
        }
        if (changed) save(context, plans)
        arm(context, plans, force = true)
    }

    private fun allowed(context: Context, user: String, workspace: String): Boolean {
        val scope = prefs(context)
        val ids = JSONArray(scope.getString("workspaces", "[]"))
        return scope.getString("user", null) == user &&
            (0 until ids.length()).any { ids.getString(it) == workspace }
    }

    private fun put(context: Context, plans: JSONObject, incoming: JSONObject): Boolean {
        val key = incoming.getInt("id").toString()
        val old = plans.optJSONObject(key)
        val now = System.currentTimeMillis()
        val normalizedWall = LocalDateTime.parse(incoming.getString("wall")).toString()
        incoming.put("wall", normalizedWall)
        if (incoming.has("cacheWall")) incoming.put("cacheWall", normalizedWall)
        val sameRule = old != null && old.optString("rule") == incoming.optString("rule") &&
            old.optString("workspace") == incoming.optString("workspace") &&
            !incoming.optBoolean("absolute")
        if (sameRule && old != null) {
            val oldWall = old.getString("wall")
            val skipped = incoming.optString("skipDate") == oldWall.substringBefore("T")
            if (!skipped && !old.optBoolean("completed") &&
                target(old) <= now) incoming.put("wall", oldWall)
            if (old.optBoolean("completed")) incoming.put("completed", true)
            if (old.has("lastDate")) {
                incoming.put("lastDate", old.getString("lastDate"))
                if (incoming.getString("wall").substringBefore("T") <= old.getString("lastDate")) {
                    incoming.put("wall", oldWall)
                }
            }
            if (old.optString("cacheWall") == incoming.getString("wall") &&
                old.optString("privacy") == incoming.optString("privacy") &&
                (incoming.optString("cacheWall") != incoming.getString("wall") ||
                    old.optLong("calculatedAt") > incoming.optLong("calculatedAt"))) {
                for (field in listOf("cacheWall", "calculatedAt", "summaryTitle", "summaryBody")) {
                    incoming.put(field, old.opt(field))
                }
            }
        }
        if (old != null && incoming.has("repeat") && old.has("lastDate")) {
            incoming.put("lastDate", old.getString("lastDate"))
            if (incoming.getString("wall").substringBefore("T") == old.getString("lastDate")) {
                nextWall(incoming, now)?.let { incoming.put("wall", it) }
            }
        }
        // Clear an already posted item when its schedule or privacy changes.
        if (old != null && (!sameRule || old.optString("privacy") != incoming.optString("privacy"))) {
            NotificationManagerCompat.from(context).cancel(key.toInt())
        }
        if (old?.toString() == incoming.toString()) return false
        plans.put(key, incoming)
        if (old?.optString("wall") != incoming.optString("wall") ||
            old?.optString("privacy") != incoming.optString("privacy")) prepare(context, incoming)
        return true
    }

    private fun advance(wall: LocalDateTime, kind: String, interval: Long = 1): LocalDateTime? = when (kind) {
        "daily" -> wall.plusDays(1)
        "weekly" -> wall.plusWeeks(1)
        "monthly" -> wall.plusMonths(1)
        "month_end" -> wall.plusMonths(1).with(TemporalAdjusters.lastDayOfMonth())
        "recurring_daily" -> wall.plusDays(interval)
        "recurring_weekly" -> wall.plusWeeks(interval)
        "recurring_monthly" -> wall.plusMonths(interval)
        "recurring_yearly" -> wall.plusYears(interval)
        else -> null
    }

    private fun nextWall(plan: JSONObject, now: Long): String? {
        var wall = LocalDateTime.parse(plan.getString("wall"))
        do {
            wall = advance(wall, plan.optString("repeat"), plan.optLong("intervalCount", 1L).coerceAtLeast(1L))
                ?: return null
            if (plan.has("endDate") && wall.toLocalDate().toString() > plan.getString("endDate")) return null
        } while (wall.atZone(zone()).toInstant().toEpochMilli() <= now)
        return wall.toString()
    }

    fun deliver(context: Context) {
        ensureChannels(context)
        val plans = plans(context)
        val now = System.currentTimeMillis()
        for ((key, plan) in plans.entries()) {
            if (plan.optBoolean("completed") || target(plan) > now) continue
            if (plan.optString("repeat") in setOf("weekly", "monthly", "month_end")) {
                // After a long shutdown, deliver the latest due report only.
                var latest = LocalDateTime.parse(plan.getString("wall"))
                while (true) {
                    val candidate = advance(latest, plan.getString("repeat")) ?: break
                    if (millis(candidate.toString()) > now) break
                    latest = candidate
                }
                plan.put("wall", latest.toString())
            }
            val wall = plan.getString("wall")
            val date = wall.substringBefore("T")
            val next = nextWall(plan, now)
            val staleDaily = plan.optString("repeat") == "daily" && date != wallTime(now).toLocalDate().toString()
            val expired = now - target(plan) > plan.optLong("window", Long.MAX_VALUE)
            val skipped = staleDaily || expired || date == plan.optString("skipDate") ||
                date == plan.optString("lastDate")
            var status = "Skipped expired or suppressed reminder"
            if (!skipped) status = post(context, plan, now)
            plan.put("lastDate", date)
            if (next != null) plan.put("wall", next) else plan.put("completed", true)
            plan.remove("cacheWall")
            plan.remove("summaryTitle")
            plan.remove("summaryBody")
            if (key.toInt() == testId) plans.remove(key)
            save(context, plans)
            record(context, status)
            if (next != null) prepare(context, plan)
        }
        arm(context, plans, force = true)
    }

    private fun record(context: Context, status: String) {
        prefs(context).edit().putString("status", status)
            .putLong("executionAt", System.currentTimeMillis()).apply()
        android.util.Log.i("PayprNotifications", status)
    }

    private fun post(context: Context, plan: JSONObject, now: Long): String {
        val manager = NotificationManagerCompat.from(context)
        if (!manager.areNotificationsEnabled()) return "Blocked by notification permission"
        val channelId = plan.getString("channel")
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            context.getSystemService(NotificationManager::class.java)
                .getNotificationChannel(channelId)?.importance in listOf(null, NotificationManager.IMPORTANCE_NONE)
        ) return "Notification channel unavailable or blocked"
        val id = plan.getInt("id")
        val fresh = plan.optString("cacheWall") == plan.optString("wall") &&
            plan.optLong("calculatedAt") in (now - freshness)..now
        val title = if (fresh) plan.getString("summaryTitle") else plan.getString("title")
        val body = if (fresh) plan.getString("summaryBody") else plan.getString("body")
        fun tap(action: String? = null): PendingIntent = PendingIntent.getActivity(
            context, id, Intent(context, MainActivity::class.java)
                .setAction(if (action == null) open else "$open.$action")
                .addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
                .putExtra("payprPayload", plan.optString("payload"))
                .putExtra("payprAction", action),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val builder = NotificationCompat.Builder(context, channelId)
            .setSmallIcon(R.drawable.ic_paypr_notification)
            .setContentTitle(title).setContentText(body)
            .setStyle(NotificationCompat.BigTextStyle().bigText(body))
            .setContentIntent(tap()).setAutoCancel(true)
            .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
            .setPriority(if (channelId == "paypr_summaries") NotificationCompat.PRIORITY_DEFAULT
                else NotificationCompat.PRIORITY_HIGH)
        if (plan.optBoolean("quickAdd")) builder.addAction(0, "Add Expense", tap("add_expense"))
        return try {
            manager.notify(id, builder.build())
            if (id == testId && plan.optBoolean("scheduledTest")) "Scheduled test notification posted"
            else if (id == testId) "Immediate test notification posted"
            else if (channelId == "paypr_alerts") "Budget alert posted"
            else if (fresh) "Personalized summary posted"
            else if (channelId == "paypr_summaries") "Summary reminder posted"
            else "Reminder posted"
        } catch (_: SecurityException) {
            "Blocked by notification permission"
        }
    }

    fun financialDataChanged(context: Context, user: String, workspace: String, expenseToday: Boolean) {
        val data = plans(context)
        val today = wallTime(System.currentTimeMillis()).toLocalDate().toString()
        for ((_, plan) in data.entries()) {
            if (plan.optString("user") != user || plan.optString("workspace") != workspace) continue
            if (plan.optString("repeat") == "daily" && expenseToday) plan.put("skipDate", today)
            if (plan.optString("channel") == "paypr_summaries") {
                plan.remove("cacheWall")
                plan.put("invalidatedAt", System.currentTimeMillis())
                prepare(context, plan)
            }
        }
        save(context, data)
    }

    fun consumeResponse(intent: Intent?): Map<String, String?>? {
        if (intent?.action?.startsWith(open) != true) return null
        val payload = intent.getStringExtra("payprPayload")
        val action = intent.getStringExtra("payprAction")
        intent.removeExtra("payprPayload")
        intent.removeExtra("payprAction")
        return if (payload.isNullOrEmpty()) null else mapOf("payload" to payload, "actionId" to action)
    }

    fun bind(context: Context, messenger: BinaryMessenger, launch: (() -> Map<String, String?>?)? = null): MethodChannel {
        val bridge = MethodChannel(messenger, channel)
        bridge.setMethodCallHandler { call, result ->
            try {
                val data = plans(context)
                when (call.method) {
                    "hasExactAlarmAccess" -> result.success(exact(context))
                    "initialize" -> {
                        ensureChannels(context)
                        result.success(null)
                    }
                    "openSettings" -> {
                        context.startActivity(Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                            .putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName)
                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                        result.success(null)
                    }
                    "openPowerSettings" -> {
                        context.startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
                            .setData(android.net.Uri.fromParts("package", context.packageName, null))
                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                        result.success(null)
                    }
                    "financialDataChanged" -> {
                        financialDataChanged(context, requireNotNull(call.argument<String>("user")),
                            requireNotNull(call.argument<String>("workspace")),
                            call.argument<Boolean>("expenseToday") == true)
                        result.success(null)
                    }
                    "replaceWorkspace" -> {
                        val user = requireNotNull(call.argument<String>("user"))
                        val workspace = requireNotNull(call.argument<String>("workspace"))
                        if (!allowed(context, user, workspace)) {
                            result.success(null)
                            return@setMethodCallHandler
                        }
                        val incoming = call.argument<List<Map<String, Any?>>>("plans").orEmpty()
                            .map { JSONObject(it) }
                        val ids = incoming.map { it.getInt("id").toString() }.toSet()
                        var changed = false
                        for ((key, plan) in data.entries()) {
                            val retainBudget = plan.optString("channel") == "paypr_alerts" &&
                                call.argument<Boolean>("budgetAlerts") == true &&
                                plan.optString("privacy") == call.argument<String>("privacy")
                            if (plan.optString("user") == user && plan.optString("workspace") == workspace &&
                                key !in ids && !retainBudget) {
                                cancel(context, data, key)
                                changed = true
                            }
                        }
                        for (plan in incoming) changed = put(context, data, plan) || changed
                        if (changed) save(context, data)
                        arm(context, data)
                        result.success(null)
                    }
                    "budget" -> {
                        val plan = JSONObject(requireNotNull(call.arguments as? Map<*, *>))
                            .put("channel", "paypr_alerts").put("completed", true)
                        val id = plan.getInt("id").toString()
                        val old = data.optJSONObject(id)
                        val user = plan.getString("user")
                        val workspace = plan.getString("workspace")
                        val posted = if (!allowed(context, user, workspace)) false
                            else if (old?.optString("rule") == plan.getString("rule")) true
                            else {
                                val status = post(context, plan, System.currentTimeMillis())
                                record(context, status)
                                if (status == "Budget alert posted") {
                                    // Keep scope and occurrence metadata for cancellation and dedupe.
                                    plan.remove("title")
                                    plan.remove("body")
                                    plan.remove("payload")
                                    data.put(id, plan)
                                    save(context, data)
                                    true
                                } else false
                            }
                        result.success(posted)
                    }
                    "cancel", "cancelWorkspace", "cancelAll", "scope" -> {
                        val ids = call.argument<List<String>>("workspaces").orEmpty().toSet()
                        val scope = prefs(context).edit()
                        if (call.method == "scope") {
                            scope.putString("user", call.argument<String>("user"))
                                .putString("workspaces", JSONArray(ids).toString())
                        } else if (call.method == "cancelAll") {
                            scope.remove("user").remove("workspaces")
                        } else if (call.method == "cancelWorkspace") {
                            val previous = JSONArray(prefs(context).getString("workspaces", "[]"))
                            val remaining = (0 until previous.length()).map(previous::getString)
                                .filter { it != call.argument<String>("workspace") }
                            scope.putString("workspaces", JSONArray(remaining).toString())
                        }
                        scope.apply()
                        for ((key, plan) in data.entries()) {
                            val remove = when (call.method) {
                                "cancel" -> key == call.argument<Number>("id").toString()
                                "cancelWorkspace" -> plan.optString("workspace") == call.argument<String>("workspace")
                                "scope" -> key.toInt() != testId && (plan.optString("user") != call.argument<String>("user") ||
                                    plan.optString("workspace") !in ids)
                                else -> true
                            }
                            if (remove) cancel(context, data, key)
                        }
                        save(context, data)
                        arm(context, data)
                        result.success(null)
                    }
                    "diagnostics" -> {
                        val pending = data.entries().map { it.second }.filter { !it.optBoolean("completed") }
                        result.success(mapOf(
                            "mode" to if (exact(context)) "Exact with inexact backup" else "Inexact",
                            "timezone" to zone().id,
                            "next" to pending.minOfOrNull(::target),
                            "count" to pending.size,
                            "last" to prefs(context).getString("status", null),
                            "lastAt" to prefs(context).getLong("executionAt", 0L),
                            "background" to when {
                                Build.VERSION.SDK_INT >= Build.VERSION_CODES.P &&
                                    context.getSystemService(ActivityManager::class.java).isBackgroundRestricted -> "Restricted"
                                context.getSystemService(PowerManager::class.java)
                                    .isIgnoringBatteryOptimizations(context.packageName) -> "Allowed"
                                else -> "Managed by device"
                            },
                            "blockedChannels" to if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O)
                                context.getSystemService(NotificationManager::class.java).notificationChannels
                                    .filter { it.id.startsWith("paypr_") && it.importance == NotificationManager.IMPORTANCE_NONE }
                                    .map { it.name.toString() } else emptyList<String>(),
                        ))
                    }
                    "test" -> {
                        val now = System.currentTimeMillis()
                        val at = now + minute
                        val sample = JSONObject().put("id", testId)
                            .put("title", "Paypr notification test")
                            .put("body", if (call.arguments == true) "Your scheduled test was delivered." else "Your immediate test was delivered.")
                            .put("channel", "paypr_reminders").put("absolute", true)
                            .put("epoch", at).put("wall", wallTime(at).toString()).put("window", 60 * minute)
                            .put("scheduledTest", call.arguments == true)
                        if (call.arguments == true) {
                            put(context, data, sample)
                            save(context, data)
                            arm(context, data)
                        } else record(context, post(context, sample, now))
                        result.success(null)
                    }
                    "preparation" -> {
                        val plan = data.optJSONObject((call.arguments as Number).toInt().toString())
                        result.success(plan?.toString())
                    }
                    "prepared" -> {
                        val plan = data.optJSONObject(call.argument<Number>("id").toString())
                        val calculatedAt = call.argument<Number>("calculatedAt")?.toLong() ?: 0L
                        if (plan != null && plan.getString("wall") == call.argument<String>("wall") &&
                            plan.optString("privacy") == call.argument<String>("privacy") &&
                            plan.optString("workspace") == call.argument<String>("workspace") &&
                            plan.optString("user") == call.argument<String>("user") &&
                            plan.optString("rule") == call.argument<String>("rule") &&
                            maxOf(plan.optLong("calculatedAt"), plan.optLong("invalidatedAt")) <= calculatedAt) {
                            plan.put("cacheWall", plan.getString("wall"))
                            plan.put("calculatedAt", calculatedAt)
                            plan.put("summaryTitle", call.argument<String>("summaryTitle"))
                            plan.put("summaryBody", call.argument<String>("summaryBody"))
                            save(context, data)
                        }
                        result.success(null)
                    }
                    "launch" -> result.success(launch?.invoke())
                    else -> result.notImplemented()
                }
            } catch (error: Exception) {
                result.error("notification_alarm", error.message, null)
            }
        }
        return bridge
    }
}

class NotificationAlarmReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            "com.paypr.app.NOTIFICATION_WAKE" -> NotificationAlarms.deliver(context)
            Intent.ACTION_TIME_CHANGED, Intent.ACTION_TIMEZONE_CHANGED ->
                NotificationAlarms.restore(context, clockChanged = true)
            else -> NotificationAlarms.restore(context)
        }
    }
}
