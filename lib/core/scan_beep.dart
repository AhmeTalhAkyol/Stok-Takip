import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Barkod okutulduğunda POS tarzı kısa "dıt" sesi ve hafif dokunsal geri bildirim verir.
/// Windows masaüstü sürümünde fiziksel barkod okuyucunun kendi sesi olduğu için sessiz kalır.
class ScanBeep {
  ScanBeep._();

  static const _channel = MethodChannel('stok_takip/beep');

  static Future<void> play() async {
    if (!kIsWeb && Platform.isWindows) return;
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
