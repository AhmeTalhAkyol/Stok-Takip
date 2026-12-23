import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stok_takip/core/theme_controller.dart';
import 'package:stok_takip/data/app_database.dart';

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  test('tema tercihi app_state tablosunda saklanır ve geri yüklenir', () async {
    final db = await AppDatabase.open(path: inMemoryDatabasePath);
    addTearDown(db.close);

    final c1 = ThemeController(db);
    await c1.load();
    expect(c1.mode, ThemeMode.system);

    await c1.setMode(ThemeMode.dark);
    expect(c1.mode, ThemeMode.dark);

    final c2 = ThemeController(db);
    await c2.load();
    expect(c2.mode, ThemeMode.dark);
  });
}
