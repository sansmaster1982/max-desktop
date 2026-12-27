package one.maxim.maxim_messenger

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.provider.Settings
import androidx.lifecycle.Lifecycle
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/** One device-local preference and a single, content-free notification. */
internal class LocalAlerts {
    private var channel: MethodChannel? = null

    fun attach(activity: FlutterFragmentActivity, engine: FlutterEngine) {
        detach()
        val context = activity.applicationContext
        val prefs = context.getSharedPreferences("local_alerts", Context.MODE_PRIVATE)
        val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val methods = MethodChannel(engine.dartExecutor.binaryMessenger, "maxim/local_alerts")
        channel = methods
        methods.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "soundSettings" -> {
                        if (Build.VERSION.SDK_INT < 26 || activity.isFinishing || activity.isDestroyed) {
                            result.success(false)
                        } else {
                            val intent = if (manager.getNotificationChannel(CHANNEL) != null) {
                                Intent(Settings.ACTION_CHANNEL_NOTIFICATION_SETTINGS)
                                    .putExtra(Settings.EXTRA_CHANNEL_ID, CHANNEL)
                            } else {
                                Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                            }
                            activity.startActivity(intent.putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName))
                            result.success(true)
                        }
                    }
                    "state" -> {
                        val enabled = prefs.getBoolean("enabled", false)
                        val allowed = allowed(context, manager)
                        result.success(if (!enabled) "off" else if (allowed) "on" else "blocked")
                    }
                    "enable" -> {
                        if (Build.VERSION.SDK_INT >= 26) {
                            manager.createNotificationChannel(
                                NotificationChannel(
                                    CHANNEL,
                                    context.getString(R.string.local_messages_channel),
                                    NotificationManager.IMPORTANCE_DEFAULT
                                )
                            )
                        }
                        val granted = allowed(context, manager)
                        if (granted) prefs.edit().putBoolean("enabled", true).apply()
                        result.success(granted)
                    }
                    "disable" -> {
                        prefs.edit().putBoolean("enabled", false).apply()
                        manager.cancel(ID)
                        result.success(true)
                    }
                    "show" -> {
                        if (prefs.getBoolean("enabled", false) &&
                            !activity.isFinishing && !activity.isDestroyed &&
                            activity.lifecycle.currentState == Lifecycle.State.CREATED &&
                            CallWindow.current == null && allowed(context, manager)
                        ) {
                            show(context, manager)
                        }
                        result.success(null)
                    }
                    "clear" -> {
                        manager.cancel(ID)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            } catch (_: RuntimeException) {
                // A revoked permission or a failing system service must not affect delivery.
                result.error("unavailable", "Уведомления недоступны", null)
            }
        }
    }

    fun detach() {
        channel?.setMethodCallHandler(null)
        channel = null
    }

    private fun allowed(context: Context, manager: NotificationManager): Boolean {
        if (Build.VERSION.SDK_INT >= 33 &&
            context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) return false
        if (Build.VERSION.SDK_INT >= 24 && !manager.areNotificationsEnabled()) return false
        if (Build.VERSION.SDK_INT >= 26 &&
            manager.getNotificationChannel(CHANNEL)?.importance == NotificationManager.IMPORTANCE_NONE
        ) return false
        return true
    }

    @Suppress("DEPRECATION")
    private fun show(context: Context, manager: NotificationManager) {
        val open = Intent.makeMainActivity(android.content.ComponentName(context, MainActivity::class.java))
            .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP)
        val pending = PendingIntent.getActivity(context, 0, open, PendingIntent.FLAG_IMMUTABLE)
        val builder = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(context, CHANNEL)
                      else Notification.Builder(context)
        manager.notify(
            ID,
            builder.setSmallIcon(android.R.drawable.stat_notify_chat)
                .setContentTitle("MAXIM")
                .setContentText(context.getString(R.string.local_messages_text))
                .setContentIntent(pending)
                .setVisibility(Notification.VISIBILITY_PRIVATE)
                .setCategory(Notification.CATEGORY_MESSAGE)
                .setOnlyAlertOnce(true)
                .setAutoCancel(true)
                .build()
        )
    }

    private companion object {
        const val CHANNEL = "local_messages"
        const val ID = 701
    }
}
