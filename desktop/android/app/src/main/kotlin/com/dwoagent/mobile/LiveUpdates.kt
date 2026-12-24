package com.dwoagent.mobile

import android.Manifest
import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.app.NotificationCompat
import androidx.core.graphics.drawable.IconCompat
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.util.UUID

private const val LIVE_ID = 0x44574f
private const val LIVE_CHANNEL = "dwo_inbox_live"
private const val EVENT_CHANNEL = "dwo_session_events_v2"
private const val LIFETIME = 100_000L

/** All operations, including the potentially slow SystemUI probes, run on a serial task queue. */
internal class LiveUpdates(private val activity: Activity) : MethodChannel.MethodCallHandler {
    private val context = activity.applicationContext
    private val manager = context.getSystemService(NotificationManager::class.java)!!
    private val vendor = LiveUpdateVendor(context, manager)
    private val decisions by lazy { context.getSharedPreferences("dwo_pending_decisions", Context.MODE_PRIVATE) }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "status" -> result.success(status())
                "publish" -> result.success(publish(call))
                "consumeApproval" -> result.success(consumeApproval(call))
                "cancel" -> {
                    val id = call.argument<Number>("id")?.toInt() ?: LIVE_ID
                    manager.cancel(id)
                    if (id == LIVE_ID) vendor.cancel(id)
                    result.success(true)
                }
                "openSettings", "openChannelSettings" -> {
                    val channel = call.method == "openChannelSettings"
                    if (channel) ensureChannel(true, call.argument("channelName"))
                    activity.runOnUiThread { result.success(openSettings(channel)) }
                }
                else -> result.notImplemented()
            }
        } catch (_: SecurityException) {
            if (call.method == "status") result.success(null) else result.success(false)
        } catch (_: RuntimeException) {
            result.error("notification_unavailable", "Android notification unavailable", null)
        }
    }

    private fun notificationsEnabled(): Boolean =
        (Build.VERSION.SDK_INT < 33 ||
            context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) ==
                PackageManager.PERMISSION_GRANTED) && manager.areNotificationsEnabled()

    private fun channelImportance(id: String): Int? =
        if (Build.VERSION.SDK_INT >= 26) manager.getNotificationChannel(id)?.importance else null

    private fun ensureChannel(live: Boolean, label: String?) {
        if (Build.VERSION.SDK_INT < 26) return
        val id = if (live) LIVE_CHANNEL else EVENT_CHANNEL
        val previous = manager.getNotificationChannel(id)
        if (previous != null && (label.isNullOrBlank() || previous.name == label)) return
        val name = label?.takeIf { it.isNotBlank() } ?: "DwoAgent"
        // Preserve user overrides and the existing channel ID across upgrades.
        val channel = previous ?: NotificationChannel(
            id, name, if (live) NotificationManager.IMPORTANCE_DEFAULT else NotificationManager.IMPORTANCE_HIGH,
        ).apply {
            setSound(null, null)
            enableVibration(false)
            if (live) setShowBadge(false)
        }
        channel.name = name
        manager.createNotificationChannel(channel)
    }

    private fun promotionAllowed(): Boolean? = if (Build.VERSION.SDK_INT >= 36) {
        runCatching { manager.canPostPromotedNotifications() }.getOrNull()
    } else null

    private fun current() = manager.activeNotifications.firstOrNull { it.id == LIVE_ID }?.notification

    private fun status(): Map<String, Any?> {
        val live = current()
        val allowed = promotionAllowed()
        val importance = channelImportance(LIVE_CHANNEL)
        val platform = vendor.capability()
        // Only the framework flag on the active notification confirms Android promotion.
        // OEM templates can be accepted without the OS ever displaying a capsule.
        return mapOf(
            "vendor" to vendor.brand,
            "sdk" to Build.VERSION.SDK_INT,
            "notifications" to notificationsEnabled(),
            "channelEnabled" to (importance != NotificationManager.IMPORTANCE_NONE),
            "promotionSupported" to (Build.VERSION.SDK_INT >= 36),
            "allowed" to allowed,
            "posted" to (live != null),
            "eligible" to if (Build.VERSION.SDK_INT >= 36 && live != null) {
                runCatching { live.hasPromotableCharacteristics() }.getOrNull()
            } else null,
            "promoted" to (Build.VERSION.SDK_INT >= 36 && live != null &&
                (live.flags and Notification.FLAG_PROMOTED_ONGOING) != 0),
            "vendorEnabled" to platform.enabled,
            "vendorRoute" to (platform.route ?: if (allowed == true) "android_live" else "notification"),
            "focusVersion" to platform.focusVersion,
        )
    }

    // Use the same explicit activity intents as flutter_local_notifications. The plugin
    // owns both onNewIntent and cold-launch delivery; avoid a second tap callback.
    private fun tap(id: Int, payload: String, stop: Boolean = false): PendingIntent {
        val intent = Intent(context, MainActivity::class.java).apply {
            action = if (stop) "SELECT_FOREGROUND_NOTIFICATION" else "SELECT_NOTIFICATION"
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            putExtra("notificationId", id)
            putExtra("payload", payload)
            if (stop) {
                putExtra("actionId", "stopTracking")
                putExtra("cancelNotification", true)
            }
        }
        return PendingIntent.getActivity(
            context, id, intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    // An exported activity can receive arbitrary extras. Issue an opaque,
    // one-time capability per button and bind it to this exact topic and
    // approval. Android extras alone must never authorize a tool call.
    private fun approvalActions(call: MethodCall, id: Int, payload: String): List<NotificationCompat.Action> {
        val request = call.argument<String>("approvalId")?.takeIf { it.length in 1..256 } ?: return emptyList()
        val allowLabel = call.argument<String>("allowLabel") ?: return emptyList()
        val denyLabel = call.argument<String>("denyLabel") ?: return emptyList()
        val edit = decisions.edit()
        val now = System.currentTimeMillis()
        val saved = decisions.all
        saved.forEach { (key, value) ->
            val item = runCatching { JSONObject(value as String) }.getOrNull()
            if (item == null || item.optLong("until") <= now || item.optInt("notification") == id) {
                edit.remove(key)
            }
        }
        if (saved.size > 128) return emptyList<NotificationCompat.Action>().also { edit.apply() }
        val actions = listOf(true to allowLabel, false to denyLabel).map { (allow, label) ->
            val key = "dwo.approval." + UUID.randomUUID()
            val record = JSONObject().put("request", request).put("notification", id)
                .put("payload", payload).put("allow", allow).put("until", now + 15 * 60_000L)
            edit.putString(key, record.toString())
            val intent = Intent(context, MainActivity::class.java).apply {
                action = "SELECT_FOREGROUND_NOTIFICATION"
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
                putExtra("actionId", key)
                putExtra("notificationId", id)
                putExtra("payload", payload)
                putExtra("cancelNotification", id != LIVE_ID)
            }
            val tap = PendingIntent.getActivity(context, key.hashCode(), intent,
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_ONE_SHOT or PendingIntent.FLAG_CANCEL_CURRENT)
            NotificationCompat.Action.Builder(0, label, tap).setAuthenticationRequired(true).build()
        }
        edit.apply()
        return actions
    }

    private fun consumeApproval(call: MethodCall): Map<String, Any>? {
        val key = call.argument<String>("key")?.takeIf { it.startsWith("dwo.approval.") && it.length == 49 }
            ?: return null
        val record = decisions.getString(key, null)?.let { JSONObject(it) } ?: return null
        if (record.optString("payload") != call.argument<String>("payload") ||
            record.optLong("until") <= System.currentTimeMillis()) return null
        val edit = decisions.edit()
        decisions.all.forEach { (name, value) ->
            val row = runCatching { JSONObject(value as String) }.getOrNull()
            if (row?.optString("request") == record.getString("request") &&
                row.optString("payload") == record.getString("payload")) edit.remove(name)
        }
        if (!edit.commit()) return null
        return mapOf("id" to record.getString("request"), "allow" to record.getBoolean("allow"))
    }

    private fun publish(call: MethodCall): Boolean {
        val kind = call.argument<String>("kind") ?: "progress"
        val live = kind == "progress"
        val id = if (live) LIVE_ID else
            call.argument<Number>("id")?.toInt()?.takeUnless { it == LIVE_ID } ?: return false
        if (!notificationsEnabled()) return false
        val channel = if (live) LIVE_CHANNEL else EVENT_CHANNEL
        ensureChannel(live, call.argument("channelName"))
        val importance = channelImportance(channel)
        if (importance == NotificationManager.IMPORTANCE_NONE) return false

        val title = call.argument<String>("title")?.ifBlank { null } ?: "DwoAgent"
        val body = call.argument<String>("body").orEmpty()
        val label = call.argument<String>("shortText").orEmpty()
        val payload = call.argument<String>("payload") ?: "dwo.inbox.live"
        val open = tap(id, payload)
        val openLabel = call.argument<String>("openLabel")
        val decisions = approvalActions(call, id, payload)
        val max = call.argument<Number>("max")?.toInt()?.takeIf { it > 0 }
        val value = max?.let { call.argument<Number>("progress")?.toInt()?.coerceIn(0, it) }
        val canPromote = live && importance != NotificationManager.IMPORTANCE_MIN &&
            call.argument<Boolean>("promote") == true && promotionAllowed() == true
        val public = NotificationCompat.Builder(context, channel)
            .setSmallIcon(R.drawable.ic_dwo_notification)
            .setContentTitle("DwoAgent")
            .setContentIntent(open)
            .setOngoing(live)
            .setAutoCancel(!live)
            .build()

        fun build(enhanced: Boolean): Notification {
            val builder = NotificationCompat.Builder(context, channel)
                .setSmallIcon(R.drawable.ic_dwo_notification)
                .setContentTitle(title)
                .setContentText(body)
                .setContentIntent(open)
                .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
                .setPublicVersion(public)
                .setOngoing(live)
                .setShowWhen(!live)
                .setOnlyAlertOnce(live)
                .setAutoCancel(!live)
                .setPriority(if (live) NotificationCompat.PRIORITY_DEFAULT else NotificationCompat.PRIORITY_HIGH)
            if (decisions.isNotEmpty()) {
                decisions.forEach { builder.addAction(it) }
            } else if (!openLabel.isNullOrBlank()) {
                builder.addAction(NotificationCompat.Action.Builder(0, openLabel, open)
                    .setAuthenticationRequired(true).build())
            }
            if (!live) {
                // Regular topic alerts are independent from the tracked live card.
                builder.setCategory(if (kind == "failed") NotificationCompat.CATEGORY_ERROR
                    else NotificationCompat.CATEGORY_STATUS)
                if (label.isNotBlank()) builder.setSubText(label)
                if (body.isNotBlank()) builder.setStyle(NotificationCompat.BigTextStyle().bigText(body))
                return builder.build()
            }

            val timeout = call.argument<Number>("timeoutMs")?.toLong() ?: LIFETIME
            builder.setCategory(NotificationCompat.CATEGORY_PROGRESS).setTimeoutAfter(timeout)
            val stop = call.argument<String>("stopLabel")
            if (decisions.isEmpty() && !stop.isNullOrBlank()) {
                builder.addAction(NotificationCompat.Action.Builder(0, stop, tap(id, payload, true))
                    .setAuthenticationRequired(true).build())
            }
            if (enhanced && Build.VERSION.SDK_INT >= 36) {
                if (max != null && value != null) {
                    val style = NotificationCompat.ProgressStyle()
                    style.addProgressSegment(NotificationCompat.ProgressStyle.Segment(max))
                        .setProgress(value)
                    if (vendor.brand == "oppo") {
                        style.setProgressTrackerIcon(
                            IconCompat.createWithResource(context, R.drawable.ic_dwo_notification),
                        )
                    }
                    builder.setStyle(style)
                } else {
                    builder.setStyle(NotificationCompat.BigTextStyle().bigText(body))
                }
                builder.setRequestPromotedOngoing(canPromote)
                    .setShortCriticalText(vendor.chip(label, max, value))
            } else if (max != null && value != null) {
                builder.setProgress(max, value, false)
            }
            if (enhanced && importance != NotificationManager.IMPORTANCE_MIN &&
                (Build.VERSION.SDK_INT < 36 || canPromote)) {
                vendor.decorate(builder, label, open, openLabel, max, value) { current() }
            }
            return builder.build()
        }

        try {
            manager.notify(id, build(true))
        } catch (denied: SecurityException) {
            throw denied
        } catch (_: RuntimeException) {
            manager.notify(id, build(false))
        } catch (_: LinkageError) {
            // Some OEM builds expose only part of the matching framework API.
            manager.notify(id, build(false))
        }
        return true
    }

    private fun openSettings(channel: Boolean): Boolean {
        if (activity.isFinishing || activity.isDestroyed) return false
        fun open(intent: Intent) = try {
            activity.startActivity(intent)
            true
        } catch (_: RuntimeException) {
            false
        }
        val pkg = context.packageName
        if (channel && Build.VERSION.SDK_INT >= 26 && open(
                Intent(Settings.ACTION_CHANNEL_NOTIFICATION_SETTINGS)
                    .putExtra(Settings.EXTRA_APP_PACKAGE, pkg)
                    .putExtra(Settings.EXTRA_CHANNEL_ID, LIVE_CHANNEL)
            )) return true
        if (!channel && Build.VERSION.SDK_INT >= 36 && manager.areNotificationsEnabled() && open(
                Intent(Settings.ACTION_APP_NOTIFICATION_PROMOTION_SETTINGS)
                    .putExtra(Settings.EXTRA_APP_PACKAGE, pkg)
            )) return true
        if (Build.VERSION.SDK_INT >= 26 && open(
                Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                    .putExtra(Settings.EXTRA_APP_PACKAGE, pkg)
            )) return true
        return open(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$pkg")))
    }
}
