import 'dart:io';

import 'package:http/http.dart' as http;

import '../data/app_database.dart';

/// Telefonun sistem saati yanlış olsa bile internetten alınan gerçek tarih/saati kullanır.
/// İnternet yoksa son bilinen saat farkını (veya cihaz saatini) kullanmaya devam eder.
class TrustedClock {
  TrustedClock._();

  static const _stateKey = 'clock_offset_ms';
  static Duration _offset = Duration.zero;
  static bool _syncedFromNetwork = false;

  static bool get isSyncedFromNetwork => _syncedFromNetwork;
  static Duration get offset => _offset;

  /// Güvenilir yerel tarih/saat.
  static DateTime now() => DateTime.now().add(_offset);

  /// Uygulama açılışında son kaydedilen saat farkını yükler.
  static Future<void> loadSavedOffset(AppDatabase appDb) async {
    final rows = await appDb.db.query('app_state', where: 'key = ?', whereArgs: [_stateKey]);
    if (rows.isEmpty) return;
    final ms = int.tryParse(rows.first['value'] as String);
    if (ms != null) _offset = Duration(milliseconds: ms);
  }

  static Future<void> _persistOffset(AppDatabase? appDb) async {
    if (appDb == null) return;
    await appDb.db.rawInsert(
      'INSERT OR REPLACE INTO app_state(key, value) VALUES(?, ?)',
      [_stateKey, _offset.inMilliseconds.toString()],
    );
  }

  /// HTTP `Date` başlığından (RFC 7231) saat farkını günceller.
  static Future<bool> syncFromHttpDate(
    String? dateHeader, {
    AppDatabase? appDb,
    DateTime? deviceNow,
  }) async {
    if (dateHeader == null || dateHeader.trim().isEmpty) return false;
    try {
      final serverUtc = HttpDate.parse(dateHeader.trim());
      final localRef = deviceNow ?? DateTime.now();
      final nextOffset = serverUtc.toLocal().difference(localRef);
      // 2 saniyeden küçük farkları cihaz saatiyle aynı kabul et (gereksiz kaymayı önler).
      _offset = nextOffset.abs() < const Duration(seconds: 2) ? Duration.zero : nextOffset;
      _syncedFromNetwork = true;
      await _persistOffset(appDb);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// İnternetten hafif bir `HEAD` isteğiyle gerçek saat bilgisini alır.
  static Future<bool> syncFromNetwork({
    http.Client? client,
    AppDatabase? appDb,
  }) async {
    final c = client ?? http.Client();
    final ownsClient = client == null;
    try {
      final resp = await c
          .head(Uri.parse('https://www.google.com/generate_204'))
          .timeout(const Duration(seconds: 4));
      return await syncFromHttpDate(resp.headers['date'], appDb: appDb);
    } catch (_) {
      return false;
    } finally {
      if (ownsClient) c.close();
    }
  }

  /// Testlerde saat farkını sıfırlamak için.
  static void resetForTest() {
    _offset = Duration.zero;
    _syncedFromNetwork = false;
  }
}
