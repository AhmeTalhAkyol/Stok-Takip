import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stok_takip/core/day_cutoff_store.dart';
import 'package:stok_takip/data/app_database.dart';

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  test('varsayılan 22:00 ayarıyla 22:00 sonrası satışlar sonraki güne gider', () {
    const settings = DayCutoffSettings();
    expect(settings.cutoffHour, 22);
    final after22 = DateTime(2026, 12, 23, 22, 15);
    expect(settings.currentDayStart(after22), DateTime(2026, 12, 23, 22, 0));
    expect(settings.currentDayEnd(after22), DateTime(2026, 12, 24, 22, 0));

    final nextAfternoon = DateTime(2026, 12, 24, 15, 0);
    expect(settings.currentDayStart(nextAfternoon), DateTime(2026, 12, 23, 22, 0));
    expect(settings.currentDayEnd(nextAfternoon), DateTime(2026, 12, 24, 22, 0));
  });

  test('gece 03:00 gün sonu ayarıyla 00:30 satışı dünkü vardiyaya sayılır', () {
    const settings = DayCutoffSettings(cutoffHour: 3, cutoffMinute: 0);
    final atMidnight30 = DateTime(2026, 12, 24, 0, 30);
    expect(settings.currentDayStart(atMidnight30), DateTime(2026, 12, 23, 3, 0));
    expect(settings.currentDayEnd(atMidnight30), DateTime(2026, 12, 24, 3, 0));

    final atMorning10 = DateTime(2026, 12, 24, 10, 0);
    expect(settings.currentDayStart(atMorning10), DateTime(2026, 12, 24, 3, 0));
    expect(settings.currentDayEnd(atMorning10), DateTime(2026, 12, 25, 3, 0));
  });

  test('manuel gün sonu kapatma yeni dönem başlangıcını öne çeker ve diske kaydedilir', () async {
    final db = await AppDatabase.open(path: inMemoryDatabasePath);
    addTearDown(db.close);
    final store = DayCutoffStore(db);

    final closedAt = DateTime(2026, 12, 24, 22, 30);
    await store.save(DayCutoffSettings(
      cutoffHour: 0,
      cutoffMinute: 0,
      manualPeriodStart: closedAt,
    ));

    final loaded = await store.load();
    expect(loaded.currentDayStart(DateTime(2026, 12, 24, 23, 0)), closedAt);
    // Planlanan gün başlangıcı manuel kapatmadan etkilenmez (haftalık/aylık rapor kaymaz).
    expect(loaded.scheduledDayStart(DateTime(2026, 12, 24, 23, 0)), DateTime(2026, 12, 24, 0, 0));
    // Ertesi gün 00:05'te saatlik kesim manuel kapatmadan yeni olduğu için 00:00'a geçer
    expect(loaded.currentDayStart(DateTime(2026, 12, 25, 0, 5)), DateTime(2026, 12, 25, 0, 0));
  });
}
