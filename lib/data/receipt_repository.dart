import '../core/text_fold.dart';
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

  /// Kaydedilen fişleri en yeniden eskiye listeler.
  /// [query] verilirse tedarikçi adı veya fiş no üzerinde Türkçe duyarsız arama yapar.
  Future<List<ReceiptSummary>> listReceipts({String? query, int limit = 100}) async {
    final rows = await _appDb.db.rawQuery('''
      SELECT
        r.id,
        r.supplier_name,
        r.receipt_no,
        r.receipt_date,
        r.total_amount_kurus,
        COUNT(e.id) AS line_count,
        COALESCE(SUM(e.quantity), 0) AS total_quantity,
        COALESCE(SUM(
          CASE WHEN p.is_weighted = 1
            THEN (e.quantity * e.unit_purchase_price_kurus + 500) / 1000
            ELSE e.quantity * e.unit_purchase_price_kurus
          END
        ), 0) AS computed_total_kurus
      FROM receipts r
      LEFT JOIN stock_entries e ON e.receipt_id = r.id
      LEFT JOIN products p ON p.barcode = e.barcode
      GROUP BY r.id
      ORDER BY r.receipt_date DESC, r.rowid DESC
    ''');

    final q = query?.trim() ?? '';
    final folded = foldForSearch(q);
    final results = <ReceiptSummary>[];
    for (final m in rows) {
      final receipt = Receipt.fromMap(m);
      if (folded.isNotEmpty) {
        final matchSupplier = foldForSearch(receipt.supplierName).contains(folded);
        final matchNo = receipt.receiptNo != null && foldForSearch(receipt.receiptNo!).contains(folded);
        if (!matchSupplier && !matchNo) continue;
      }
      results.add(ReceiptSummary(
        receipt: receipt,
        lineCount: m['line_count'] as int,
        totalQuantity: m['total_quantity'] as int,
        computedTotalKurus: m['computed_total_kurus'] as int,
      ));
      if (results.length >= limit) break;
    }
    return results;
  }

  /// Bir fişe ait tüm satırları ürün adlarıyla birlikte getirir.
  Future<List<ReceiptEntryDetail>> getEntries(String receiptId) async {
    final rows = await _appDb.db.rawQuery('''
      SELECT
        e.id,
        e.receipt_id,
        e.barcode,
        e.quantity,
        e.unit_purchase_price_kurus,
        e.vat_rate,
        p.name AS product_name,
        p.is_weighted AS is_weighted
      FROM stock_entries e
      JOIN products p ON p.barcode = e.barcode
      WHERE e.receipt_id = ?
      ORDER BY e.rowid ASC
    ''', [receiptId]);
    return [
      for (final m in rows)
        ReceiptEntryDetail(
          entry: StockEntry.fromMap(m),
          productName: m['product_name'] as String,
          isWeighted: ((m['is_weighted'] as int?) ?? 0) == 1,
        ),
    ];
  }
}
