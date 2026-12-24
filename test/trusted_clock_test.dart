import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stok_takip/core/trusted_clock.dart';
import 'package:stok_takip/data/app_database.dart';

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  tearDown(TrustedClock.resetForTest);

  test('TrustedClock HTTP Date başlığından saat farkını hesaplar ve diske kaydeder', () async {
    final db = await AppDatabase.open(path: inMemoryDatabasePath);
    addTearDown(db.close);

    final mockClient = MockClient(
      (_) async => http.Response(
        '',
        204,
        headers: {'date': 'Thu, 24 Dec 2026 12:00:00 GMT'},
      ),
    );

    final ok = await TrustedClock.syncFromNetwork(client: mockClient, appDb: db);
    expect(ok, true);
    expect(TrustedClock.isSyncedFromNetwork, true);

    final expectedUtc = DateTime.utc(2026, 12, 24, 12, 0, 0).toLocal();
    final diff = TrustedClock.now().difference(expectedUtc).abs();
    expect(diff < const Duration(seconds: 5), true);

    // Yeni açılışta kaydedilen fark geri yüklenir
    TrustedClock.resetForTest();
    await TrustedClock.loadSavedOffset(db);
    final diffAfterReload = TrustedClock.now().difference(expectedUtc).abs();
    expect(diffAfterReload < const Duration(seconds: 5), true);
  });
}
