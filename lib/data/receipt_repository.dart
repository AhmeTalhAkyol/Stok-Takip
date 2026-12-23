import '../domain/models.dart';
import 'app_database.dart';

class ReceiptRepository {
  ReceiptRepository(this._appDb);
  final AppDatabase _appDb;

  /// Fişi, satırlarını ve stok güncellemelerini TEK transaction içinde kaydeder.
  /// Herhangi bir adım başarısız olursa hepsi geri alınır.
  Future<void> confirmReceipt(Receipt receipt, List<StockEntry> entries) async {
    if (entries.isEmpty) {
      throw ArgumentError('Fişte en az bir satır olmalı.');
    }
    await _appDb.db.transaction((txn) async {
      await txn.insert('receipts', receipt.toMap());
      for (final e in entries) {
        await txn.insert('stock_entries', e.toMap());
        final updated = await txn.rawUpdate(
          'UPDATE products SET current_stock = current_stock + ? WHERE barcode = ?',
          [e.quantity, e.barcode],
        );
        if (updated != 1) {
          throw StateError('Ürün bulunamadı: ${e.barcode}');
        }
      }
    });
  }
}
