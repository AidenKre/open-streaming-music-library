package com.example.frontend

import android.app.Application
import android.media.MediaCodecList
import android.os.Build
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterJNI
import io.flutter.embedding.engine.dart.PlatformMessageHandler
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * Answers which codecs the device can decode in every Flutter engine of the
 * process. A headset button or another media app starts the media service, which
 * makes an engine and runs `main` in it without an activity. The service also
 * destroys its engine and makes a new one while the process lives on, so
 * answering in one engine at the start is not enough.
 */
class OsmlApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        FlutterInjector.setInstance(
            FlutterInjector.Builder().setFlutterJNIFactory(CodecAnsweringFactory()).build(),
        )
    }
}

private class CodecAnsweringFactory : FlutterJNI.Factory() {
    override fun provideFlutterJNI(): FlutterJNI = CodecAnsweringJNI()
}

private class CodecAnsweringJNI : FlutterJNI() {
    /**
     * Called with the engine's messenger before the engine runs any Dart, and
     * with null when the engine is destroyed.
     */
    override fun setPlatformMessageHandler(handler: PlatformMessageHandler?) {
        super.setPlatformMessageHandler(handler)
        if (handler is BinaryMessenger) answerCodecs(handler)
    }
}

private fun answerCodecs(messenger: BinaryMessenger) {
    MethodChannel(messenger, "osml/codecs")
        .setMethodCallHandler { call, result ->
            if (call.method == "decodableAudioCodecs") {
                result.success(decodableAudioCodecs())
            } else {
                result.notImplemented()
            }
        }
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
