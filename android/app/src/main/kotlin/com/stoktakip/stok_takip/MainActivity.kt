package com.stoktakip.stok_takip

import android.media.AudioManager
import android.media.ToneGenerator
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var toneGenerator: ToneGenerator? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "stok_takip/beep")
            .setMethodCallHandler { call, result ->
                if (call.method == "beep") {
                    playBeep()
                    result.success(null)
                } else {
                    result.notImplemented()
                }
            }
    }

    private fun playBeep() {
        try {
            if (toneGenerator == null) {
                toneGenerator = ToneGenerator(AudioManager.STREAM_MUSIC, 90)
            }
            toneGenerator?.startTone(ToneGenerator.TONE_PROP_BEEP, 110)
        } catch (_: Exception) {
            // Ses donanımı meşgulse sessizce devam et.
        }
    }

    override fun onDestroy() {
        toneGenerator?.release()
        toneGenerator = null
        super.onDestroy()
    }
}
