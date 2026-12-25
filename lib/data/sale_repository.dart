import '../core/money.dart';
import '../core/scale_barcode.dart';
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

  /// Satış kaydı bulunan tüm (yıl, ay) çiftlerini en yeniden eskiye döndürür.
  Future<List<({int year, int month})>> listAvailableMonths() async {
    final rows = await _appDb.db.rawQuery('SELECT sale_date FROM sales');
    final set = <({int year, int month})>{};
    for (final r in rows) {
      final d = DateTime.parse(r['sale_date'] as String).toLocal();
      set.add((year: d.year, month: d.month));
    }
    final list = set.toList()
      ..sort((a, b) {
        final y = b.year.compareTo(a.year);
        return y != 0 ? y : b.month.compareTo(a.month);
      });
    return list;
  }

  /// Belirli tarih aralığındaki (gün sonu / haftalık / aylık) satış özetini ve
  /// ürün bazında satılan kg/adet toplamlarını döndürür.
  ///
  /// Not: Eski/senkronize kayıtlarda UTC (`+00:00` / `Z`) veya yerel ISO tarihler
  /// karışık bulunabileceğinden SQLite'tan ±1 günlük güvenlik payıyla çekilip
  /// kesin aralık kontrolü yerel `DateTime` üzerinden yapılır.
  Future<SalesReportSummary> getReport({
    required DateTime from,
    required DateTime to,
  }) async {
    final fromLocal = from.toLocal();
    final toLocal = to.toLocal();
    final sqlFrom = fromLocal.subtract(const Duration(days: 1)).toIso8601String();
    final sqlTo = toLocal.add(const Duration(days: 1)).toIso8601String();

    final saleRows = await _appDb.db.rawQuery('''
      SELECT
        id,
        sale_date,
        payment_method,
        subtotal_kurus,
        final_total_kurus,
        price_adjustment_kurus
      FROM sales
      WHERE sale_date >= ? AND sale_date < ?
    ''', [sqlFrom, sqlTo]);

    final matchingIds = <String>{};
    var subtotalKurus = 0;
    var finalTotalKurus = 0;
    var totalAdjustmentKurus = 0;
    var adjustedSaleCount = 0;
    var cashTotalKurus = 0;
    var cardTotalKurus = 0;

    for (final s in saleRows) {
      final dt = DateTime.parse(s['sale_date'] as String).toLocal();
      if (dt.isBefore(fromLocal) || !dt.isBefore(toLocal)) continue;
      matchingIds.add(s['id'] as String);
      final sub = (s['subtotal_kurus'] as num).toInt();
      final fin = (s['final_total_kurus'] as num).toInt();
      final adj = (s['price_adjustment_kurus'] as num).toInt();
      subtotalKurus += sub;
      finalTotalKurus += fin;
      totalAdjustmentKurus += adj;
      if (adj != 0) adjustedSaleCount++;
      if (s['payment_method'] == 'card') {
        cardTotalKurus += fin;
      } else {
        cashTotalKurus += fin;
      }
    }

    if (matchingIds.isEmpty) {
      return const SalesReportSummary(
        saleCount: 0,
        subtotalKurus: 0,
        finalTotalKurus: 0,
        totalAdjustmentKurus: 0,
        adjustedSaleCount: 0,
        cashTotalKurus: 0,
        cardTotalKurus: 0,
        byProduct: [],
      );
    }

    final itemRows = await _appDb.db.rawQuery('''
      SELECT
        si.sale_id,
        si.barcode,
        p.name AS product_name,
        si.is_weighted,
        si.quantity,
        si.line_total_kurus,
        si.vat_rate,
        si.vat_kurus,
        p.purchase_price_kurus AS prod_purchase_net,
        p.vat_rate AS prod_vat_rate
      FROM sale_items si
      JOIN sales s ON s.id = si.sale_id
      JOIN products p ON p.barcode = si.barcode
      WHERE s.sale_date >= ? AND s.sale_date < ?
    ''', [sqlFrom, sqlTo]);

    // Her ürünün en son mal kabul alış fiyatını (KDV dahil) tek sorguda al.
    final lastCostRows = await _appDb.db.rawQuery('''
      SELECT e.barcode, e.unit_purchase_price_kurus
      FROM stock_entries e
      JOIN receipts r ON r.id = e.receipt_id
      ORDER BY r.receipt_date DESC, e.rowid DESC
    ''');
    final latestReceiptCostByBarcode = <String, int>{};
    for (final c in lastCostRows) {
      final bc = c['barcode'] as String;
      latestReceiptCostByBarcode.putIfAbsent(
        bc,
        () => (c['unit_purchase_price_kurus'] as num).toInt(),
      );
    }

    final byKey = <(String, String, bool), (int qty, int rev, int cost)>{};
    var totalVatKurus = 0;
    var totalCostKurus = 0;
    var costedRevenueKurus = 0;
    var uncostedItemCount = 0;
    final vatByRate = <int, int>{};
    for (final r in itemRows) {
      if (!matchingIds.contains(r['sale_id'] as String)) continue;
      final vatRate = (r['vat_rate'] as int?) ?? 1;
      final vatKurus = (r['vat_kurus'] as num?)?.toInt() ?? 0;
      totalVatKurus += vatKurus;
      if (vatKurus > 0) {
        vatByRate[vatRate] = (vatByRate[vatRate] ?? 0) + vatKurus;
      }
      final barcode = r['barcode'] as String;
      final isWeighted = ((r['is_weighted'] as int?) ?? 0) == 1;
      final qty = (r['quantity'] as num).toInt();
      final rev = (r['line_total_kurus'] as num).toInt();

      final prodPurchaseNet = (r['prod_purchase_net'] as num?)?.toInt() ?? 0;
      final prodVat = (r['prod_vat_rate'] as num?)?.toInt() ?? 1;
      final unitCostGross = latestReceiptCostByBarcode[barcode] ??
          (prodPurchaseNet > 0 ? Money.addVat(prodPurchaseNet, prodVat) : 0);

      var lineCost = 0;
      if (unitCostGross > 0) {
        lineCost = isWeighted
            ? ScaleBarcode.lineTotalKurus(qty, unitCostGross)
            : qty * unitCostGross;
        totalCostKurus += lineCost;
        costedRevenueKurus += rev;
      } else {
        uncostedItemCount++;
      }

      final key = (barcode, r['product_name'] as String, isWeighted);
      final prev = byKey[key] ?? (0, 0, 0);
      byKey[key] = (prev.$1 + qty, prev.$2 + rev, prev.$3 + lineCost);
    }

    final byProduct = [
      for (final e in byKey.entries)
        ProductSalesSummary(
          barcode: e.key.$1,
          productName: e.key.$2,
          isWeighted: e.key.$3,
          totalQuantity: e.value.$1,
          totalRevenueKurus: e.value.$2,
          totalCostKurus: e.value.$3,
        ),
    ]..sort((a, b) {
        final revCmp = b.totalRevenueKurus.compareTo(a.totalRevenueKurus);
        if (revCmp != 0) return revCmp;
        return a.productName.toLowerCase().compareTo(b.productName.toLowerCase());
      });

    return SalesReportSummary(
      saleCount: matchingIds.length,
      subtotalKurus: subtotalKurus,
      finalTotalKurus: finalTotalKurus,
      totalAdjustmentKurus: totalAdjustmentKurus,
      adjustedSaleCount: adjustedSaleCount,
      cashTotalKurus: cashTotalKurus,
      cardTotalKurus: cardTotalKurus,
      totalVatKurus: totalVatKurus,
      vatByRate: vatByRate,
      totalCostKurus: totalCostKurus,
      costedRevenueKurus: costedRevenueKurus,
      uncostedItemCount: uncostedItemCount,
      byProduct: byProduct,
    );
  }
}
