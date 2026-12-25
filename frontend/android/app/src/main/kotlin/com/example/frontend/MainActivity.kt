package com.example.frontend

import android.app.usage.StorageStatsManager
import android.os.Build
import android.os.StatFs
import android.os.storage.StorageManager
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.io.File
import java.io.IOException

class MainActivity : AudioServiceActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        // How large the volume that holds a folder is. The system may take
        // seconds to say, so it is not asked on the main thread.
        MethodChannel(
            messenger,
            "osml/device_storage",
            StandardMethodCodec.INSTANCE,
            messenger.makeBackgroundTaskQueue(),
        ).setMethodCallHandler { call, result ->
            if (call.method == "volumeBytes") {
                result.success(volumeBytes(File(call.arguments as String)))
            } else {
                result.notImplemented()
            }
        }
    }

    /** Null when the system does not say. */
    private fun volumeBytes(folder: File): Long? = try {
        if (Build.VERSION.SDK_INT >= 26) {
            // The number the system's settings show. StatFs leaves out what
            // the system itself takes.
            val volume = getSystemService(StorageManager::class.java).getUuidForPath(folder)
            getSystemService(StorageStatsManager::class.java).getTotalBytes(volume)
        } else {
            StatFs(folder.path).totalBytes
        }
    } catch (e: IOException) {
        null
    }
}
