package com.dwoagent.mobile

import android.content.Intent
import android.os.Build
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec

class MainActivity : FlutterActivity() {
    private external fun initDwoConnect(context: android.content.Context): Boolean
    private val backgroundConnection = BackgroundConnection(this)
    private val downloads = DownloadExport(this)
    private val updates = AndroidAppUpdate(this)
    private val speechImport = SpeechModelImport(this)

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        downloads.detach()
        updates.detach()
        speechImport.detach()
        backgroundConnection.detach()
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (!updates.onActivityResult(requestCode) &&
            !downloads.onActivityResult(requestCode, resultCode, data) &&
            !speechImport.onActivityResult(requestCode, resultCode, data)) {
            super.onActivityResult(requestCode, resultCode, data)
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Serial background delivery keeps OEM provider queries off the UI thread.
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        MethodChannel(messenger, "com.dwoagent.mobile/downloads")
            .setMethodCallHandler(downloads)
        MethodChannel(messenger, "com.dwoagent.mobile/updates")
            .setMethodCallHandler(updates)
        MethodChannel(messenger, "com.dwoagent.mobile/speech_import")
            .setMethodCallHandler(speechImport)
        MethodChannel(messenger, "com.dwoagent.mobile/background_connection")
            .setMethodCallHandler(backgroundConnection)
        MethodChannel(
            messenger, "com.dwoagent.mobile/live_updates",
            StandardMethodCodec.INSTANCE, messenger.makeBackgroundTaskQueue(),
        ).setMethodCallHandler(LiveUpdates(this))
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.dwoagent.mobile/pairing")
            .setMethodCallHandler { call, result ->
                if (call.method == "loadConnect") {
                    try {
                        System.loadLibrary("dwo_connect")
                        result.success(initDwoConnect(applicationContext))
                    } catch (_: UnsatisfiedLinkError) {
                        result.error("connect_unavailable", "Dwo Connect unavailable", null)
                    }
                    return@setMethodCallHandler
                }
                if (call.method != "deviceInfo") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val name = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N_MR1) {
                    try {
                        Settings.Global.getString(contentResolver, Settings.Global.DEVICE_NAME)
                    } catch (_: SecurityException) {
                        null
                    }
                } else null
                result.success(mapOf("name" to name, "model" to Build.MODEL))
            }
    }

}
