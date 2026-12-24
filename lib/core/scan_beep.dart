import 'package:flutter/services.dart';

/// Barkod okutulduğunda POS tarzı kısa "dıt" sesi ve hafif dokunsal geri bildirim verir.
class ScanBeep {
  ScanBeep._();

  static const _channel = MethodChannel('stok_takip/beep');

  static Future<void> play() async {
    try {
      await HapticFeedback.lightImpact();
    } catch (_) {}
    try {
      await _channel.invokeMethod<void>('beep');
    } catch (_) {
      try {
        await SystemSound.play(SystemSoundType.click);
      } catch (_) {}
    }
  }
}
