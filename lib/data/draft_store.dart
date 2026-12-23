import 'dart:convert';

import '../features/receipt/receipt_draft.dart';
import 'app_database.dart';

/// Yarım kalan taslak fişi app_state tablosunda JSON olarak saklar.
/// Uygulama kapansa/çökse bile taslak kaybolmaz.
class DraftStore {
  DraftStore(this._appDb);
  final AppDatabase _appDb;
  static const _key = 'active_receipt_draft';

  Future<void> save(ReceiptDraft draft) => _appDb.db.rawInsert(
        'INSERT OR REPLACE INTO app_state(key, value) VALUES(?, ?)',
        [_key, jsonEncode(draft.toJson())],
      );

  Future<ReceiptDraft?> load() async {
    final rows = await _appDb.db.query('app_state', where: 'key = ?', whereArgs: [_key]);
    if (rows.isEmpty) return null;
    try {
      return ReceiptDraft.fromJson(jsonDecode(rows.first['value'] as String) as Map<String, dynamic>);
    } catch (_) {
      await clear(); // bozuk kayıt
      return null;
    }
  }

  Future<void> clear() => _appDb.db.delete('app_state', where: 'key = ?', whereArgs: [_key]);
}
