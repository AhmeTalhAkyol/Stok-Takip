import '../domain/models.dart';
import 'app_database.dart';

class SaleRepository {
  SaleRepository(this._appDb);
  final AppDatabase _appDb;

  /// Satışı, satırlarını ve stok düşüşünü TEK SQLite transaction içinde kaydeder.
  Future<void> recordSale(Sale sale, List<SaleItem> items) async {
    if (items.isEmpty) {
      throw ArgumentError('Satışta en az bir ürün olmalı.');
    }
    await _appDb.db.transaction((txn) async {
      await txn.insert('sales', sale.toMap());
      for (final item in items) {
        await txn.insert('sale_items', item.toMap());
        final updated = await txn.rawUpdate(
          'UPDATE products SET current_stock = current_stock - ? WHERE barcode = ?',
          [item.quantity, item.barcode],
        );
        if (updated != 1) {
          throw StateError('Ürün bulunamadı: ${item.barcode}');
        }
      }
    });
  }

  /// Belirli tarih aralığındaki (gün sonu / haftalık / aylık) satış özetini ve
  /// ürün bazında satılan kg/adet toplamlarını döndürür.
  Future<SalesReportSummary> getReport({
    required DateTime from,
    required DateTime to,
  }) async {
    final fromIso = from.toIso8601String();
    final toIso = to.toIso8601String();

    final aggRows = await _appDb.db.rawQuery('''
      SELECT
        COUNT(*) AS sale_count,
        COALESCE(SUM(subtotal_kurus), 0) AS subtotal_kurus,
        COALESCE(SUM(final_total_kurus), 0) AS final_total_kurus,
        COALESCE(SUM(price_adjustment_kurus), 0) AS total_adjustment_kurus,
        COALESCE(SUM(CASE WHEN price_adjustment_kurus != 0 THEN 1 ELSE 0 END), 0) AS adjusted_count,
        COALESCE(SUM(CASE WHEN payment_method = 'cash' THEN final_total_kurus ELSE 0 END), 0) AS cash_total,
        COALESCE(SUM(CASE WHEN payment_method = 'card' THEN final_total_kurus ELSE 0 END), 0) AS card_total
      FROM sales
      WHERE sale_date >= ? AND sale_date < ?
    ''', [fromIso, toIso]);

    final a = aggRows.first;

    final productRows = await _appDb.db.rawQuery('''
      SELECT
        si.barcode,
        p.name AS product_name,
        si.is_weighted,
        COALESCE(SUM(si.quantity), 0) AS total_qty,
        COALESCE(SUM(si.line_total_kurus), 0) AS total_rev
      FROM sale_items si
      JOIN sales s ON s.id = si.sale_id
      JOIN products p ON p.barcode = si.barcode
      WHERE s.sale_date >= ? AND s.sale_date < ?
      GROUP BY si.barcode, p.name, si.is_weighted
      ORDER BY total_rev DESC, p.name COLLATE NOCASE
    ''', [fromIso, toIso]);

    return SalesReportSummary(
      saleCount: (a['sale_count'] as num).toInt(),
      subtotalKurus: (a['subtotal_kurus'] as num).toInt(),
      finalTotalKurus: (a['final_total_kurus'] as num).toInt(),
      totalAdjustmentKurus: (a['total_adjustment_kurus'] as num).toInt(),
      adjustedSaleCount: (a['adjusted_count'] as num).toInt(),
      cashTotalKurus: (a['cash_total'] as num).toInt(),
      cardTotalKurus: (a['card_total'] as num).toInt(),
      byProduct: [
        for (final r in productRows)
          ProductSalesSummary(
            barcode: r['barcode'] as String,
            productName: r['product_name'] as String,
            isWeighted: ((r['is_weighted'] as int?) ?? 0) == 1,
            totalQuantity: (r['total_qty'] as num).toInt(),
            totalRevenueKurus: (r['total_rev'] as num).toInt(),
          ),
      ],
    );
  }
}
