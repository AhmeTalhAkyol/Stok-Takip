import '../core/money.dart';
import '../core/scale_barcode.dart';
import '../core/trusted_clock.dart';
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
        price_adjustment_kurus,
        COALESCE(cash_amount_kurus, 0) AS cash_amount_kurus,
        COALESCE(card_amount_kurus, 0) AS card_amount_kurus,
        COALESCE(is_cancelled, 0) AS is_cancelled
      FROM sales
      WHERE sale_date >= ? AND sale_date < ?
        AND COALESCE(is_cancelled, 0) = 0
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
      final rawCash = (s['cash_amount_kurus'] as num?)?.toInt() ?? 0;
      final rawCard = (s['card_amount_kurus'] as num?)?.toInt() ?? 0;
      if (rawCash > 0 || rawCard > 0) {
        cashTotalKurus += rawCash;
        cardTotalKurus += rawCard;
      } else if (s['payment_method'] == 'card') {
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
        COALESCE(si.returned_quantity, 0) AS returned_quantity,
        si.unit_price_kurus,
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
      WHERE COALESCE(r.is_deleted, 0) = 0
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
      final barcode = r['barcode'] as String;
      final isWeighted = ((r['is_weighted'] as int?) ?? 0) == 1;
      final origQty = (r['quantity'] as num).toInt();
      final returnedQty = (r['returned_quantity'] as num?)?.toInt() ?? 0;
      final qty = origQty - returnedQty;
      if (qty <= 0) continue;

      final vatRate = (r['vat_rate'] as int?) ?? 1;
      final origLineTotal = (r['line_total_kurus'] as num).toInt();
      final origVatKurus = (r['vat_kurus'] as num?)?.toInt() ?? 0;
      final rev = returnedQty > 0
          ? (origLineTotal * qty + origQty ~/ 2) ~/ origQty
          : origLineTotal;
      final vatKurus = returnedQty > 0
          ? (origVatKurus * qty + origQty ~/ 2) ~/ origQty
          : origVatKurus;

      totalVatKurus += vatKurus;
      if (vatKurus > 0) {
        vatByRate[vatRate] = (vatByRate[vatRate] ?? 0) + vatKurus;
      }

      final prodPurchaseNet = (r['prod_purchase_net'] as num?)?.toInt() ?? 0;
      final prodVat = (r['prod_vat_rate'] as num?)?.toInt() ?? 1;
      // Ürün kartındaki güncel alış fiyatı (fiş onayı, düzenleme veya Excel aktarımıyla güncellenir)
      // önceliklidir; girilmemişse en son fiş alış fiyatına düşülür.
      final unitCostGross = prodPurchaseNet > 0
          ? Money.addVat(prodPurchaseNet, prodVat)
          : (latestReceiptCostByBarcode[barcode] ?? 0);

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

  /// Belirli tarih aralığındaki tekil satışları en yeniden eskiye listeler (iptaller dahil).
  Future<List<SaleHistoryItem>> listSales({
    required DateTime from,
    required DateTime to,
  }) async {
    final fromLocal = from.toLocal();
    final toLocal = to.toLocal();
    final sqlFrom = fromLocal.subtract(const Duration(days: 1)).toIso8601String();
    final sqlTo = toLocal.add(const Duration(days: 1)).toIso8601String();

    final rows = await _appDb.db.rawQuery('''
      SELECT
        s.*,
        COUNT(si.id) AS item_count
      FROM sales s
      LEFT JOIN sale_items si ON si.sale_id = s.id
      WHERE s.sale_date >= ? AND s.sale_date < ?
      GROUP BY s.id
      ORDER BY s.sale_date DESC, s.rowid DESC
    ''', [sqlFrom, sqlTo]);

    final results = <SaleHistoryItem>[];
    for (final m in rows) {
      final sale = Sale.fromMap(m);
      if (sale.saleDate.isBefore(fromLocal) || !sale.saleDate.isBefore(toLocal)) continue;
      results.add(SaleHistoryItem(
        sale: sale,
        itemCount: (m['item_count'] as num).toInt(),
      ));
    }
    results.sort((a, b) => b.sale.saleDate.compareTo(a.sale.saleDate));
    return results;
  }

  /// Tek bir satışa ait tüm ürünleri adlarıyla döndürür.
  Future<List<SaleItemDetail>> getSaleItems(String saleId) async {
    final rows = await _appDb.db.rawQuery('''
      SELECT si.*, p.name AS product_name
      FROM sale_items si
      JOIN products p ON p.barcode = si.barcode
      WHERE si.sale_id = ?
      ORDER BY si.rowid ASC
    ''', [saleId]);
    return [
      for (final m in rows)
        SaleItemDetail(
          item: SaleItem.fromMap(m),
          productName: m['product_name'] as String,
        ),
    ];
  }

  /// Bir satışı tamamen iptal/iade eder ve henüz iade edilmemiş tüm stokları
  /// TEK transaction içinde geri ekler. Zaten iptal edilmişse tekrar stok eklemez (idempotent).
  Future<bool> cancelSale(String saleId) async {
    final nowIso = TrustedClock.now().toIso8601String();
    return _appDb.db.transaction((txn) async {
      final rows = await txn.query('sales', where: 'id = ?', whereArgs: [saleId]);
      if (rows.isEmpty) throw StateError('Satış bulunamadı: $saleId');
      if (((rows.first['is_cancelled'] as int?) ?? 0) == 1) return false;

      final items = await txn.query('sale_items', where: 'sale_id = ?', whereArgs: [saleId]);
      for (final item in items) {
        final origQty = (item['quantity'] as num).toInt();
        final alreadyReturned = (item['returned_quantity'] as num?)?.toInt() ?? 0;
        final remaining = origQty - alreadyReturned;
        if (remaining > 0) {
          await txn.rawUpdate(
            'UPDATE products SET current_stock = current_stock + ? WHERE barcode = ?',
            [remaining, item['barcode'] as String],
          );
          await txn.update(
            'sale_items',
            {'returned_quantity': origQty, 'is_dirty': 1},
            where: 'id = ?',
            whereArgs: [item['id']],
          );
        }
      }

      await txn.update(
        'sales',
        {
          'is_cancelled': 1,
          'cancelled_at': nowIso,
          'is_dirty': 1,
        },
        where: 'id = ?',
        whereArgs: [saleId],
      );
      return true;
    });
  }

  /// Bir satıştaki seçili kalemlerin tamamını veya bir kısmını iade/iptal eder.
  /// [returnQuantitiesByItemId] haritası `sale_item.id -> iade edilecek adet/gram` içerir.
  /// Tüm kalemler tamamen iade edilirse satış otomatik olarak iptal durumuna geçer.
  Future<({int returnedAmountKurus, bool fullyCancelled})> returnSaleItems(
    String saleId,
    Map<String, int> returnQuantitiesByItemId,
  ) async {
    final nonZero = {
      for (final e in returnQuantitiesByItemId.entries)
        if (e.value > 0) e.key: e.value,
    };
    if (nonZero.isEmpty) {
      return (returnedAmountKurus: 0, fullyCancelled: false);
    }

    final nowIso = TrustedClock.now().toIso8601String();
    return _appDb.db.transaction((txn) async {
      final saleRows = await txn.query('sales', where: 'id = ?', whereArgs: [saleId]);
      if (saleRows.isEmpty) throw StateError('Satış bulunamadı: $saleId');
      final saleRow = saleRows.first;
      if (((saleRow['is_cancelled'] as int?) ?? 0) == 1) {
        return (returnedAmountKurus: 0, fullyCancelled: true);
      }

      final itemRows = await txn.query('sale_items', where: 'sale_id = ?', whereArgs: [saleId]);
      var returnedAmount = 0;
      var allFullyReturned = true;

      for (final row in itemRows) {
        final id = row['id'] as String;
        final origQty = (row['quantity'] as num).toInt();
        final prevReturned = (row['returned_quantity'] as num?)?.toInt() ?? 0;
        final remaining = origQty - prevReturned;
        final req = nonZero[id] ?? 0;
        if (req > remaining) {
          throw ArgumentError('İade miktarı kalan miktardan fazla olamaz.');
        }

        final newReturned = prevReturned + req;
        if (newReturned < origQty) allFullyReturned = false;

        if (req > 0) {
          final origLineTotal = (row['line_total_kurus'] as num).toInt();
          final lineRet = (origLineTotal * req + origQty ~/ 2) ~/ origQty;
          returnedAmount += lineRet;

          await txn.rawUpdate(
            'UPDATE products SET current_stock = current_stock + ? WHERE barcode = ?',
            [req, row['barcode'] as String],
          );
          await txn.update(
            'sale_items',
            {'returned_quantity': newReturned, 'is_dirty': 1},
            where: 'id = ?',
            whereArgs: [id],
          );
        }
      }

      if (allFullyReturned) {
        await txn.update(
          'sales',
          {
            'is_cancelled': 1,
            'cancelled_at': nowIso,
            'is_dirty': 1,
          },
          where: 'id = ?',
          whereArgs: [saleId],
        );
      } else {
        final oldSub = (saleRow['subtotal_kurus'] as num).toInt();
        final oldFin = (saleRow['final_total_kurus'] as num).toInt();
        final newSub = (oldSub - returnedAmount).clamp(0, oldSub);
        final newFin = (oldFin - returnedAmount).clamp(0, oldFin);
        final payMethod = saleRow['payment_method'] as String;
        final oldCash = (saleRow['cash_amount_kurus'] as num?)?.toInt() ??
            (payMethod == 'cash' ? oldFin : 0);
        int newCash;
        int newCard;
        if (payMethod == 'card') {
          newCash = 0;
          newCard = newFin;
        } else if (payMethod == 'cash') {
          newCash = newFin;
          newCard = 0;
        } else if (oldFin > 0) {
          newCash = ((oldCash * newFin + oldFin ~/ 2) ~/ oldFin).clamp(0, newFin);
          newCard = newFin - newCash;
        } else {
          newCash = 0;
          newCard = 0;
        }
        await txn.update(
          'sales',
          {
            'subtotal_kurus': newSub,
            'final_total_kurus': newFin,
            'price_adjustment_kurus': newFin - newSub,
            'cash_amount_kurus': newCash,
            'card_amount_kurus': newCard,
            'is_dirty': 1,
          },
          where: 'id = ?',
          whereArgs: [saleId],
        );
      }

      return (returnedAmountKurus: returnedAmount, fullyCancelled: allFullyReturned);
    });
  }
}
