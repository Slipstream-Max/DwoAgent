package com.dwoagent.mobile

import android.app.Activity
import android.content.ContentResolver
import android.content.Intent
import android.provider.OpenableColumns
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import kotlin.concurrent.thread

/** Only user-selected documents are readable. Model bytes stay off the Flutter channel. */
internal class SpeechModelImport(private val activity: Activity) : MethodChannel.MethodCallHandler {
    private data class Request(val dir: File, val files: List<String>, val result: MethodChannel.Result)
    private var pending: Request? = null

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method != "pick") return result.notImplemented()
        if (pending != null) return result.error("busy", "Picker already open", null)
        try {
            val dir = File(requireNotNull(call.argument<String>("directory"))).canonicalFile
            require(dir.parentFile in listOf(activity.cacheDir.canonicalFile, activity.codeCacheDir.canonicalFile))
            require(dir.name.startsWith("speech-import-") && dir.isDirectory)
            val files = requireNotNull(call.argument<List<String>>("files"))
            require(files.size in listOf(1, 4) && files.all { it.matches(Regex("[a-z0-9][a-z0-9.]+")) })
            pending = Request(dir, files, result)
            activity.startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = "*/*"
                putExtra(Intent.EXTRA_ALLOW_MULTIPLE, files.size > 1)
                putExtra(Intent.EXTRA_LOCAL_ONLY, true)
            }, PICK_MODEL)
        } catch (_: Exception) {
            pending = null
            result.error("picker_failed", "Cannot open the document picker", null)
        }
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != PICK_MODEL) return false
        val request = pending ?: return true
        if (resultCode != Activity.RESULT_OK || data == null) {
            pending = null
            request.result.success(false)
            return true
        }
        val clips = data.clipData
        val uris = if (clips == null) listOfNotNull(data.data)
            else List(clips.itemCount) { clips.getItemAt(it).uri }
        val resolver = activity.applicationContext.contentResolver
        thread(name = "dwo-speech-import") {
            val failure = try {
                val remaining = request.files.toMutableSet()
                require(uris.size == remaining.size)
                val buffer = ByteArray(64 * 1024)
                var total = 0L
                for (uri in uris) {
                    require(uri?.scheme == ContentResolver.SCHEME_CONTENT)
                    val name = if (uris.size == 1) request.files.single() else {
                        resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
                            ?.use { if (it.moveToFirst()) it.getString(0) else null }
                            ?: throw IllegalArgumentException()
                    }
                    // Do not use an arbitrary document display name as a path.
                    require(remaining.remove(name))
                    resolver.openInputStream(uri)?.use { input ->
                        File(request.dir, name).outputStream().use { output ->
                            while (true) {
                                val n = input.read(buffer)
                                if (n < 0) break
                                total += n
                                require(total <= MAX_BYTES)
                                output.write(buffer, 0, n)
                            }
                        }
                    } ?: throw IOException()
                }
                null
            } catch (_: IllegalArgumentException) {
                "invalid_model"
            } catch (_: Exception) {
                "read_failed"
            }
            activity.runOnUiThread {
                if (pending !== request) return@runOnUiThread
                pending = null
                if (failure == null) request.result.success(true)
                else request.result.error(failure, "Could not import speech model", null)
            }
        }
        return true
    }

    fun detach() {
        val request = pending ?: return
        pending = null
        request.result.error("interrupted", "Picker detached", null)
    }

    private companion object {
        const val PICK_MODEL = 0x4458
        const val MAX_BYTES = 170L * 1024 * 1024
    }
}
