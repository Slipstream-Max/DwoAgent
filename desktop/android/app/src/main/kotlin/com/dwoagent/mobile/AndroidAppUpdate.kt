package com.dwoagent.mobile

import android.app.Activity
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.content.pm.Signature
import android.net.ConnectivityManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import androidx.core.content.pm.PackageInfoCompat
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import kotlin.concurrent.thread

class UpdateFileProvider : FileProvider()

/** Only the app's own, newer, same-signer APK can reach the system installer. */
internal class AndroidAppUpdate(private val activity: Activity) : MethodChannel.MethodCallHandler {
    private class Request(val name: String, val result: MethodChannel.Result)

    private var pending: Request? = null

    @Suppress("DEPRECATION")
    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "versionName" -> result.success(
                activity.packageManager.getPackageInfo(activity.packageName, 0).versionName,
            )
            "unmetered" -> {
                val network = activity.getSystemService(ConnectivityManager::class.java)
                result.success(network?.activeNetwork != null && !network.isActiveNetworkMetered)
            }
            "verify", "install" -> {
                val name = call.arguments as? String
                if (name == null || !APK.matches(name)) {
                    result.error("invalid_apk", "Invalid update package name", null)
                    return
                }
                if (pending != null) {
                    result.error("busy", "Update already in progress", null)
                    return
                }
                val request = Request(name, result)
                pending = request
                validate(request, install = call.method == "install")
            }
            else -> result.notImplemented()
        }
    }

    // Archive parsing can take hundreds of milliseconds. Never block the Flutter UI.
    private fun validate(request: Request, install: Boolean) {
        thread(name = "dwo-apk-verify") {
            val file = try {
                verifiedFile(request.name)
            } catch (_: Exception) {
                null
            }
            activity.runOnUiThread {
                if (pending !== request) return@runOnUiThread
                when {
                    activity.isFinishing || activity.isDestroyed -> detach()
                    file == null -> fail("invalid_apk", "APK does not match the installed app")
                    !install -> finish(true)
                    else -> openInstaller(file)
                }
            }
        }
    }

    @Suppress("DEPRECATION")
    private fun verifiedFile(name: String): File {
        val dir = File(activity.filesDir.canonicalFile, "updates")
        val file = File(dir, name)
        check(file.isFile && file.canonicalFile == file.absoluteFile)
        val manager = activity.packageManager
        val flags = if (Build.VERSION.SDK_INT >= 28) {
            PackageManager.GET_SIGNING_CERTIFICATES
        } else {
            PackageManager.GET_SIGNATURES
        }
        val current = manager.getPackageInfo(activity.packageName, flags)
        val next = requireNotNull(manager.getPackageArchiveInfo(file.path, flags))
        val version = APK.matchEntire(name)!!.groupValues[1]
        check(next.packageName == activity.packageName && next.versionName == version)
        check(PackageInfoCompat.getLongVersionCode(next) > PackageInfoCompat.getLongVersionCode(current))
        val installedSigners = signers(current)
        check(installedSigners.isNotEmpty() && signers(next) == installedSigners)
        return file
    }

    @Suppress("DEPRECATION")
    private fun signers(info: PackageInfo): Set<Signature> {
        val certificates = if (Build.VERSION.SDK_INT >= 28) {
            info.signingInfo?.apkContentsSigners
        } else {
            info.signatures
        }
        return certificates?.toSet().orEmpty()
    }

    private fun needsPermission() = Build.VERSION.SDK_INT >= 26 &&
        !activity.packageManager.canRequestPackageInstalls()

    @Suppress("DEPRECATION")
    private fun openInstaller(file: File) {
        try {
            if (needsPermission()) {
                val settings = Intent(
                    Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                    Uri.fromParts("package", activity.packageName, null),
                )
                activity.startActivityForResult(settings, ALLOW_SOURCE)
                return
            }
            val uri = FileProvider.getUriForFile(activity, activity.packageName + ".updates", file)
            activity.startActivity(Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(uri, "application/vnd.android.package-archive")
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            })
            // Android owns the confirmation UI. Hand-off is not installation success.
            finish(true)
        } catch (_: Exception) {
            fail("installer_unavailable", "Could not open the system package installer")
        }
    }

    fun onActivityResult(requestCode: Int): Boolean {
        if (requestCode != ALLOW_SOURCE) return false
        val request = pending ?: return true
        // Settings does not guarantee RESULT_OK. Check the actual permission
        // and re-validate the file after returning from outside the app.
        if (needsPermission()) finish(false) else validate(request, install = true)
        return true
    }

    fun detach() = fail("interrupted", "Update interrupted")

    private fun finish(opened: Boolean) {
        val result = pending?.result
        pending = null
        result?.success(opened)
    }

    private fun fail(code: String, detail: String) {
        val result = pending?.result
        pending = null
        result?.error(code, detail, null)
    }

    private companion object {
        const val ALLOW_SOURCE = 0x4459
        val APK = Regex("""DwoAgent-([0-9]{1,9}\.[0-9]{1,9}\.[0-9]{1,9})-android-arm64\.apk""")
    }
}
