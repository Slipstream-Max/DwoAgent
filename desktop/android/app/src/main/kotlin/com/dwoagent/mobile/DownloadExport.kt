package com.dwoagent.mobile

import android.app.Activity
import android.content.ContentResolver
import android.content.Intent
import android.webkit.MimeTypeMap
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import kotlin.concurrent.thread

/** The document picker grants write access to just the user's chosen URI. */
internal class DownloadExport(private val activity: Activity) : MethodChannel.MethodCallHandler {
    private class Pending(val source: File, val result: MethodChannel.Result)

    private var pending: Pending? = null

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method != "save") {
            result.notImplemented()
            return
        }
        if (pending != null) {
            result.error("save_busy", "Another document is being saved", null)
            return
        }
        val path = call.argument<String>("path")
        val name = call.argument<String>("name")
        if (path.isNullOrBlank() || name.isNullOrBlank()) {
            result.error("save_invalid", "Missing download path or name", null)
            return
        }
        val mime = call.argument<String>("mimeType")
            ?.takeIf { MIME.matches(it) && it != "application/octet-stream" }
            ?: MimeTypeMap.getSingleton().getMimeTypeFromExtension(File(name).extension.lowercase())
            ?: "application/octet-stream"
        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT)
            .addCategory(Intent.CATEGORY_OPENABLE)
            .setType(mime)
            .putExtra(Intent.EXTRA_TITLE, name)
        pending = Pending(File(path), result)
        try {
            activity.startActivityForResult(intent, CREATE_DOWNLOAD)
        } catch (_: Exception) {
            pending = null
            result.error("save_unavailable", "Cannot open the document picker", null)
        }
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != CREATE_DOWNLOAD) return false
        val request = pending ?: return true
        val uri = data?.data
        when {
            resultCode == Activity.RESULT_CANCELED -> {
                pending = null
                request.result.success(false)
            }
            resultCode != Activity.RESULT_OK || uri == null ||
                uri.scheme != ContentResolver.SCHEME_CONTENT -> {
                pending = null
                request.result.error("save_failed", "Invalid destination", null)
            }
            else -> {
                // Providers may be remote. Do not block Flutter or marshal file bytes over the channel.
                val context = activity.applicationContext
                thread(name = "dwo-download-export") {
                    val saved = try {
                        val source = request.source.canonicalFile
                        require(listOf(context.cacheDir, context.codeCacheDir).any {
                            source.path.startsWith(it.canonicalPath + File.separator)
                        })
                        source.inputStream().use { input ->
                            val stream = context.contentResolver.openOutputStream(uri, "wt")
                                ?: throw IOException("Cannot open destination")
                            stream.use { input.copyTo(it, 64 * 1024) }
                        }
                        true
                    } catch (_: Exception) {
                        false
                    }
                    activity.runOnUiThread {
                        if (pending !== request) return@runOnUiThread
                        pending = null
                        if (saved) request.result.success(true)
                        else request.result.error("save_failed", "Cannot write document", null)
                    }
                }
            }
        }
        return true
    }

    fun detach() {
        val request = pending ?: return
        pending = null
        request.result.error("save_interrupted", "Document picker detached", null)
    }

    private companion object {
        const val CREATE_DOWNLOAD = 0x4457
        val MIME = Regex("[a-z0-9.+_-]+/[a-z0-9.+_-]+")
    }
}
