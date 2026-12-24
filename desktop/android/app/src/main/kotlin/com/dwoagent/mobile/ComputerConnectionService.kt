package com.dwoagent.mobile

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.provider.Settings
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import androidx.lifecycle.Lifecycle
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.Locale

private const val CONNECTION_CHANNEL = "dwo_background_connection"
private const val CONNECTION_ID = 0x445750

internal class BackgroundConnection(private val activity: MainActivity) : MethodChannel.MethodCallHandler {
    private val ownerToken = Any()

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "status" -> {
                val power = activity.getSystemService(PowerManager::class.java)
                result.success(mapOf(
                    "running" to ComputerConnectionService.running,
                    "exempt" to (power?.isIgnoringBatteryOptimizations(activity.packageName) == true),
                ))
            }
            "start" -> {
                if (!activity.lifecycle.currentState.isAtLeast(Lifecycle.State.STARTED) ||
                    activity.isFinishing || activity.isDestroyed) {
                    result.success(false)
                    return
                }
                ComputerConnectionService.start(activity.applicationContext, ownerToken, result)
            }
            "stop" -> {
                ComputerConnectionService.stop(activity.applicationContext)
                result.success(true)
            }
            "openBatterySettings" -> {
                val details = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
                    .setData(Uri.fromParts("package", activity.packageName, null))
                result.success(open(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)) ||
                    open(details))
            }
            else -> result.notImplemented()
        }
    }

    private fun open(intent: Intent) = runCatching {
        activity.startActivity(intent)
    }.isSuccess

    fun detach() = ComputerConnectionService.stop(activity.applicationContext, ownerToken)
}

/**
 * The existing Flutter engine owns the paired PC socket and event subscription.
 * Home only pauses the activity. Once the engine is detached there is no useful
 * work left for this service, and restarting it alone cannot restore that socket.
 */
class ComputerConnectionService : Service() {
    companion object {
        private val handler = Handler(Looper.getMainLooper())
        private val waiting = mutableListOf<MethodChannel.Result>()
        private var owner: Any? = null
        var running = false
            private set
        private val timeout = Runnable { complete(false) }

        private fun complete(success: Boolean) {
            handler.removeCallbacks(timeout)
            if (!success) owner = null
            val results = waiting.toList()
            waiting.clear()
            results.forEach { it.success(success) }
        }

        internal fun start(app: Context, caller: Any, result: MethodChannel.Result) {
            val notifications = app.getSystemService(NotificationManager::class.java)!!
            if (!notifications.areNotificationsEnabled() || (Build.VERSION.SDK_INT >= 26 &&
                    notifications.getNotificationChannel(CONNECTION_CHANNEL)?.importance ==
                        NotificationManager.IMPORTANCE_NONE)) {
                stop(app)
                result.success(false)
                return
            }
            owner = caller
            if (running) return result.success(true)
            waiting.add(result)
            if (waiting.size > 1) return
            handler.postDelayed(timeout, 8_000L)
            try {
                ContextCompat.startForegroundService(app, Intent(app, ComputerConnectionService::class.java))
            } catch (_: RuntimeException) {
                complete(false)
            }
        }

        internal fun stop(app: Context, caller: Any? = null) {
            if (caller != null && caller !== owner) return
            complete(false)
            if (running) {
                running = false
                app.stopService(Intent(app, ComputerConnectionService::class.java))
            }
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        try {
            val en = Locale.getDefault().language != "zh"
            val label = if (en) "Background connection" else "后台连接"
            if (Build.VERSION.SDK_INT >= 26) {
                getSystemService(NotificationManager::class.java)!!.createNotificationChannel(
                    NotificationChannel(CONNECTION_CHANNEL, label, NotificationManager.IMPORTANCE_LOW).apply {
                        setShowBadge(false)
                        setSound(null, null)
                        enableVibration(false)
                    },
                )
            }
            val open = PendingIntent.getActivity(
                this, CONNECTION_ID, Intent(this, MainActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            val notification = NotificationCompat.Builder(this, CONNECTION_CHANNEL)
                .setSmallIcon(R.drawable.ic_dwo_notification)
                .setContentTitle(if (en) "Background connection enabled" else "已开启后台连接")
                .setContentText(if (en) "Receiving updates from your computer" else "接收电脑上的话题动态")
                .setContentIntent(open)
                .setOnlyAlertOnce(true)
                .setOngoing(true)
                .setShowWhen(false)
                .setSilent(true)
                .setCategory(NotificationCompat.CATEGORY_SERVICE)
                .setPriority(NotificationCompat.PRIORITY_LOW)
                .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
                .build()
            val type = if (Build.VERSION.SDK_INT >= 29) ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE else 0
            ServiceCompat.startForeground(this, CONNECTION_ID, notification, type)
            if (owner == null) {
                // A stop or engine teardown raced the system's service launch.
                stopSelf()
            } else {
                running = true
                complete(true)
            }
        } catch (_: RuntimeException) {
            complete(false)
            stopSelf()
        }
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        running = false
        if (waiting.isEmpty()) owner = null
        ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
        super.onDestroy()
    }
}
