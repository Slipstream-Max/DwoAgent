package com.dwoagent.mobile

import android.app.Notification
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.drawable.Icon
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import androidx.core.app.NotificationCompat
import org.json.JSONObject
import java.util.Locale

/**
 * Local Android transports only. ColorOS Fluid Cloud requires an approved UPK and
 * MagicOS capsules require YOYO onboarding; neither supports generic app extras.
 * Their system ProgressStyle still works independently of that onboarding.
 */
internal class LiveUpdateVendor(
    private val context: Context,
    private val manager: NotificationManager,
) {
    val brand = listOf(Build.BRAND, Build.MANUFACTURER).firstNotNullOfOrNull {
        when (it.lowercase(Locale.ROOT)) {
            "oppo", "oneplus", "realme" -> "oppo"
            "vivo", "iqoo" -> "vivo"
            "xiaomi", "redmi", "poco" -> "xiaomi"
            "honor" -> "honor"
            else -> null
        }
    }

    // A distribution with an approved scenario can supply its assigned identifier
    // via application metadata. Never borrow a navigation, ride or delivery scene.
    @Suppress("DEPRECATION")
    private val scene by lazy {
        val key = when (brand) {
            "vivo" -> "com.dwoagent.mobile.VIVO_ATOMIC_SCENE"
            "xiaomi" -> "com.dwoagent.mobile.XIAOMI_FOCUS_BUSINESS"
            else -> null
        }
        key?.let {
            context.packageManager.getApplicationInfo(context.packageName, PackageManager.GET_META_DATA)
                .metaData?.getString(it)?.trim()?.takeIf(String::isNotEmpty)
        }
    }

    data class Capability(
        val enabled: Boolean? = null,
        val route: String? = null,
        val focusVersion: Int? = null,
    )

    // https://dev.mi.com/xiaomihyperos/documentation/detail?pId=2131 §5
    fun capability(): Capability = when (brand) {
        "xiaomi" -> {
            val version = runCatching {
                Settings.System.getInt(context.contentResolver, "notification_focus_protocol", 0)
            }.getOrNull()
            val enabled = if (version != null && version > 0) runCatching {
                val extras = Bundle().apply { putString("package", context.packageName) }
                context.contentResolver.call(
                    Uri.parse("content://miui.statusbar.notification.public"), "canShowFocus", null, extras,
                )?.getBoolean("canShowFocus")
            }.getOrNull() else null
            val ready = enabled == true && (version ?: 0) >= 2 && scene != null
            Capability(enabled, if (ready) "xiaomi_focus" else null, version)
        }
        "vivo" -> scene?.let { approved ->
            // Public vendor extensions documented at https://dev.vivo.com.cn/documentCenter/doc/896
            fun query(method: String) = runCatching {
                NotificationManager::class.java.getMethod(method, String::class.java, String::class.java)
                    .invoke(manager, context.packageName, approved) as? Boolean
            }.getOrNull()
            val enabled = query("getSceneStatus")
            val ready = enabled == true && query("isSupportCustomFun") == true
            Capability(enabled, if (ready) "vivo_atomic" else null)
        } ?: Capability()
        else -> Capability()
    }

    // Keep the compact label glanceable without ever cutting through a fraction.
    // https://developer.honor.com/cn/doc/guides/101538 recommends 3–4 characters.
    fun chip(label: String, max: Int?, value: Int?): String {
        val limit = when (brand) {
            "honor" -> 4
            "oppo" -> 5
            else -> 7
        }
        if (label.codePointCount(0, label.length) <= limit) return label
        if ('/' in label && value != null && max != null) return (value * 100L / max).toString() + "%"
        return label.substring(0, label.offsetByCodePoints(0, limit))
    }

    fun cancel(id: Int) {
        if (brand == "vivo") manager.cancel("VIVO_SUPERX_TAG", id)
    }

    fun decorate(
        builder: NotificationCompat.Builder,
        label: String,
        open: PendingIntent,
        openLabel: String?,
        max: Int?,
        value: Int?,
        current: () -> Notification?,
    ) {
        val approved = scene ?: return
        val mode = capability()
        // Keep vendor surfaces safe on the lock screen and AOD. Only the short
        // status and numeric progress are outside the framework's private view.
        val text = chip(label, max, value)
        when (mode.route) {
            "xiaomi_focus" -> builder.addExtras(
                focus(approved, text, open, openLabel, (mode.focusVersion ?: 0) >= 3),
            )
            "vivo_atomic" -> {
                val updating = current()?.extras?.getString("notification.superx.scene") == approved
                val percent = if (value != null && max != null) (value * 100L / max).toInt() else null
                builder.addExtras(atomic(approved, text, open, percent, updating))
            }
        }
    }

    // HyperOS 2 uses the ticker and base card. HyperOS 3 additionally accepts
    // param_island, with separate full-width and compact representations.
    private fun focus(
        business: String,
        text: String,
        open: PendingIntent,
        openLabel: String?,
        island: Boolean,
    ): Bundle {
        val extras = Bundle()
        val data = JSONObject().put("protocol", 1).put("business", business)
            .put("updatable", true).put("timeout", 60).put("enableFloat", false)
            .put("filterWhenNoPermission", false).put("ticker", text).put("aodTitle", text)
            .put("baseInfo", JSONObject().put("type", 2).put("title", "DwoAgent").put("content", text))
        if (!openLabel.isNullOrBlank()) {
            val name = "miui.focus.action_open"
            extras.putBundle("miui.focus.actions", Bundle().apply {
                val icon = Icon.createWithResource(context, R.drawable.ic_dwo_notification)
                putParcelable(name, Notification.Action.Builder(icon, openLabel, open).build())
            })
            data.put("hintInfo", JSONObject().put("type", 1).put("title", openLabel)
                .put("actionInfo", JSONObject().put("action", name)))
        }
        if (island) {
            val name = "miui.focus.pic_dwo"
            extras.putBundle("miui.focus.pics", Bundle().apply {
                putParcelable(name, Icon.createWithResource(context, R.mipmap.ic_launcher))
            })
            val picture = JSONObject().put("type", 1).put("pic", name)
            val left = JSONObject().put("type", 1).put("picInfo", picture)
                .put("textInfo", JSONObject().put("title", text).put("useHighLight", false))
            data.put("islandFirstFloat", false)
                .put("param_island", JSONObject().put("islandProperty", 1)
                    .put("bigIslandArea", JSONObject().put("imageTextInfoLeft", left).put("picInfo", picture))
                    .put("smallIslandArea", JSONObject().put("picInfo", picture)))
        }
        extras.putString("miui.focus.param", JSONObject().put("param_v2", data).toString())
        return extras
    }

    // OriginOS basic template 4, legacy capsule and OS 5+ dual island.
    private fun atomic(
        scene: String,
        text: String,
        open: PendingIntent,
        percent: Int?,
        updating: Boolean,
    ) = Bundle().apply {
        val icon = Icon.createWithResource(context, R.mipmap.ic_launcher)
        putString("notification.superx.scene", scene)
        putInt("notification.superx.operation", if (updating) 1 else 0)
        putInt("notification.superx.template", 4)
        putBoolean("notification.superx.showNotify", true)
        putBoolean("notification.superx.sound", false)
        putBoolean("notification.superx.dismissWhenKill", true)
        putInt("notification.superx.displays", 0x101)
        putParcelable("notification.superx.clickResp", open)
        putBundle("notification.superx.baseInfos", Bundle().apply {
            putCharSequence("notification.superx.baseInfos.title", "DwoAgent")
            putCharSequence("notification.superx.baseInfos.content", text)
            putInt("notification.superx.baseInfos.subInfo", if (percent == null) 6 else 5)
            if (percent != null) putInt("notification.superx.baseInfos.subProgress", percent)
        })
        putBundle("notification.superx.infos", Bundle())
        putBundle("notification.superx.shortInfos", Bundle().apply {
            putParcelable("notification.superx.shortInfos.image", icon)
            putParcelable("notification.superx.shortInfos.imageClickResp", open)
            putString("notification.superx.shortInfos.describeShort", "DwoAgent")
            putString("notification.superx.shortInfos.coreInfoShort", text)
        })
        putBundle("notification.superx.capsule", Bundle().apply {
            putInt("notification.superx.capsule.state", 1)
            putParcelable("notification.superx.capsule.icon", icon)
            putString("notification.superx.capsule.content", text)
            putParcelable("notification.superx.capsule.clickResp", open)
        })
        putBundle("notification.superx.island", Bundle().apply {
            putInt("island.superx.leftTemplate", 1)
            putBundle("island.superx.leftInfo", Bundle().apply {
                putParcelable("island.superx.leftInfo.icon", icon)
                putCharSequence("island.superx.leftInfo.content", text)
            })
            putInt("island.superx.rightTemplate", if (percent == null) 3 else 2)
            putBundle("island.superx.rightInfo", Bundle().apply {
                if (percent != null) putInt("island.superx.rightInfo.progressValue", percent)
            })
            putInt("island.superx.islandClick", 0)
            putParcelable("island.superx.clickResp", open)
        })
    }
}
