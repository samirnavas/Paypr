package com.paypr.app

import android.appwidget.AppWidgetManager
import android.content.ComponentName
import android.content.Intent
import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.Canvas
import android.os.Build
import android.view.View
import android.widget.FrameLayout
import android.widget.RemoteViews
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import kotlin.math.roundToInt

class MainActivity : FlutterActivity() {
    private var notificationBridge: MethodChannel? = null

    @Suppress("DEPRECATION")
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        notificationBridge = NotificationAlarms.bind(
            applicationContext, flutterEngine.dartExecutor.binaryMessenger,
        ) { NotificationAlarms.consumeResponse(intent) }
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger, WidgetBackground.channel,
        ).setMethodCallHandler { call, result ->
            if (call.method == "schedule") {
                WidgetBackground.configure(
                    applicationContext,
                    call.argument<Number>("due")?.toLong(),
                    call.argument<Boolean>("refresh") == true,
                )
                result.success(null)
            } else {
                result.notImplemented()
            }
        }
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.paypr.app/app_info",
        ).setMethodCallHandler { call, result ->
            if (call.method != "getVersion") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val info = packageManager.getPackageInfo(packageName, 0)
            val build = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                info.longVersionCode
            } else {
                info.versionCode.toLong()
            }
            result.success(info.versionName?.let { "$it ($build)" })
        }
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.paypr.app/widget_setup",
        ).setMethodCallHandler { call, result ->
            val manager = AppWidgetManager.getInstance(this)
            val provider = ComponentName(this, PayprWidgetProvider::class.java)
            try {
                when (call.method) {
                    "isInstalled" -> result.success(manager.getAppWidgetIds(provider).isNotEmpty())
                    "requestPin" -> result.success(
                        Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                            manager.isRequestPinAppWidgetSupported &&
                            manager.requestPinAppWidget(provider, null, null)
                    )
                    "preview" -> result.success(widgetPreview(
                        call.argument<Boolean>("expense") == true,
                        call.argument<Boolean>("dark") == true,
                        call.argument<String>("currency").orEmpty(),
                    ))
                    else -> result.notImplemented()
                }
            } catch (error: RuntimeException) {
                result.error("widget_setup_unavailable", error.message, null)
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        NotificationAlarms.consumeResponse(intent)?.let {
            notificationBridge?.invokeMethod("response", it)
        }
    }

    private fun widgetPreview(expense: Boolean, dark: Boolean, currency: String): ByteArray {
        val nightMode = if (dark) Configuration.UI_MODE_NIGHT_YES else Configuration.UI_MODE_NIGHT_NO
        val configuration = Configuration(resources.configuration).apply {
            uiMode = (uiMode and Configuration.UI_MODE_NIGHT_MASK.inv()) or nightMode
            fontScale = 1f
        }
        val context = createConfigurationContext(configuration)
        val layout = if (expense) R.layout.widget_expense_tracker_medium else R.layout.widget_paypr_medium
        val views = RemoteViews(packageName, layout).apply {
            setTextViewText(R.id.widget_company_name, "Paypr")
            if (expense) {
                setTextViewText(R.id.widget_today_amount, "$currency\u00a02,000")
                setTextViewText(R.id.widget_expense_spend_progress, "Month: 2,000/4,000")
                setTextViewText(R.id.widget_expense_spend_percent, "50%")
                setProgressBar(R.id.widget_expense_progress_bar, 100, 50, false)
            } else {
                setTextViewText(R.id.widget_inflow_symbol, currency)
                setTextViewText(R.id.widget_outflow_symbol, currency)
                setTextViewText(R.id.widget_cash_in_text, "2,000")
                setTextViewText(R.id.widget_cash_out_text, "1,000")
            }
        }
        val host = FrameLayout(context)
        host.addView(views.apply(context, host))
        val density = context.resources.displayMetrics.density
        val width = (340 * density).roundToInt()
        val height = (164 * density).roundToInt()
        host.measure(
            View.MeasureSpec.makeMeasureSpec(width, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(height, View.MeasureSpec.EXACTLY),
        )
        host.layout(0, 0, width, height)
        val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        return ByteArrayOutputStream().use { output ->
            try {
                host.draw(Canvas(bitmap))
                bitmap.compress(Bitmap.CompressFormat.PNG, 100, output)
                output.toByteArray()
            } finally {
                bitmap.recycle()
            }
        }
    }

    @Suppress("DEPRECATION")
    override fun onResume() {
        super.onResume()
        NotificationAlarms.restore(applicationContext)

        val currentDisplay = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            display
        } else {
            windowManager.defaultDisplay
        } ?: return

        val activeMode = currentDisplay.mode
        val preferredModeId = currentDisplay.supportedModes.filter {
            it.physicalWidth == activeMode.physicalWidth &&
                it.physicalHeight == activeMode.physicalHeight &&
                it.refreshRate in 119f..121f
        }.maxByOrNull { it.refreshRate }?.modeId ?: 0

        // Request the 120 Hz mode at the current resolution. A refresh-rate
        // hint alone allows some devices to select their 90 Hz category.
        val params = window.attributes
        if (params.preferredDisplayModeId != preferredModeId) {
            params.preferredDisplayModeId = preferredModeId
            window.attributes = params
        }
    }
}
