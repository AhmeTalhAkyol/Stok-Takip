import 'package:flutter/material.dart';

import '../data/app_database.dart';

/// Uygulamanın tema tercihini (`system`, `light`, `dark`) yerel `app_state` tablosunda saklar.
class ThemeController extends ChangeNotifier {
  ThemeController(this._appDb);

  final AppDatabase _appDb;
  static const _key = 'theme_mode';

  ThemeMode _mode = ThemeMode.system;
  ThemeMode get mode => _mode;

  Future<void> load() async {
    final rows = await _appDb.db.query('app_state', where: 'key = ?', whereArgs: [_key]);
    if (rows.isEmpty) return;
    _mode = switch (rows.first['value'] as String) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    };
  }

  Future<void> setMode(ThemeMode next) async {
    if (_mode == next) return;
    _mode = next;
    notifyListeners();
    await _appDb.db.rawInsert(
      'INSERT OR REPLACE INTO app_state(key, value) VALUES(?, ?)',
      [_key, next.name],
    );
  }
}
