package com.example.frontend

import android.app.usage.StorageStatsManager
import android.media.MediaCodecList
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
        // Which of the server's codecs this device can decode. Read once at
        // startup by CodecSupport.probe.
        MethodChannel(messenger, "osml/codecs")
            .setMethodCallHandler { call, result ->
                if (call.method == "decodableAudioCodecs") {
                    result.success(decodableAudioCodecs())
                } else {
                    result.notImplemented()
                }
            }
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

    private fun decodableAudioCodecs(): List<String> {
        val decoderTypes = MediaCodecList(MediaCodecList.ALL_CODECS).codecInfos
            .filter { !it.isEncoder }
            .flatMap { info -> info.supportedTypes.map { it.lowercase() } }
            .toSet()
        // ExoPlayer parses these containers itself but decodes through the
        // device's MediaCodec decoders. WAV (raw PCM) needs no decoder.
        val codecs = mutableListOf("pcm")
        val mimes = linkedMapOf(
            "mp3" to "audio/mpeg",
            "aac" to "audio/mp4a-latm",
            "alac" to "audio/alac",
            "flac" to "audio/flac",
        )
        for ((codec, mime) in mimes) {
            if (mime in decoderTypes) codecs.add(codec)
        }
        // ExoPlayer's FLAC playback needs the platform FLAC decoder from
        // Android 8.1 (API 27); older versions need an extension this app
        // does not bundle.
        if (Build.VERSION.SDK_INT < 27) codecs.remove("flac")
        return codecs
    }
}
