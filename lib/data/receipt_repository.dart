import '../core/money.dart';
import '../core/scale_barcode.dart';
import '../core/text_fold.dart';
import '../core/trusted_clock.dart';
import '../domain/models.dart';
import 'app_database.dart';

class ReceiptRepository {
  ReceiptRepository(this._appDb);
  final AppDatabase _appDb;

  /// Fişi, satırlarını ve stok + güncel alış fiyatı güncellemelerini TEK transaction içinde kaydeder.
  /// Eski `stock_entries` satırları asla değişmez; geçmiş alış fiyatları sabit kalır.
  /// Herhangi bir adım başarısız olursa hepsi geri alınır.
  Future<void> confirmReceipt(Receipt receipt, List<StockEntry> entries) async {
    if (entries.isEmpty) {
      throw ArgumentError('Fişte en az bir satır olmalı.');
    }
    final nowUtc = TrustedClock.now().toUtc().toIso8601String();
    await _appDb.db.transaction((txn) async {
      await txn.insert('receipts', receipt.toMap());
      for (final e in entries) {
        await txn.insert('stock_entries', e.toMap());
        final prodRows = await txn.query(
          'products',
          columns: ['vat_rate'],
          where: 'barcode = ?',
          whereArgs: [e.barcode],
        );
        if (prodRows.isEmpty) {
          throw StateError('Ürün bulunamadı: ${e.barcode}');
        }
        final productVat = (prodRows.first['vat_rate'] as num?)?.toInt() ?? 1;
        final effectiveVat = receipt.isInvoice ? e.vatRate : productVat;
        final netPurchaseKurus = Money.netFromGross(e.unitPurchasePriceKurus, effectiveVat);
        final updated = await txn.rawUpdate(
          '''UPDATE products
             SET current_stock = current_stock + ?,
                 purchase_price_kurus = CASE WHEN ? > 0 THEN ? ELSE purchase_price_kurus END,
                 updated_at = ?,
                 is_dirty = 1
             WHERE barcode = ?''',
          [e.quantity, netPurchaseKurus, netPurchaseKurus, nowUtc, e.barcode],
        );
        if (updated != 1) {
          throw StateError('Ürün bulunamadı: ${e.barcode}');
        }
      }
    });
  }

  /// Kaydedilen fiş/faturaları en yeniden eskiye listeler.
  /// [query] verilirse tedarikçi adı veya fiş/fatura no üzerinde Türkçe duyarsız arama yapar.
  /// [docType] verilirse yalnızca Fiş veya yalnızca Fatura belgelerini döndürür.
  /// [year] ve [month] verilirse yalnızca o ayın kayıtlarını döndürür.
  Future<List<ReceiptSummary>> listReceipts({
    String? query,
    ReceiptType? docType,
    int? year,
    int? month,
    int limit = 200,
  }) async {
    final rows = await _appDb.db.rawQuery('''
      SELECT
        r.id,
        r.supplier_name,
        r.receipt_no,
        r.receipt_date,
        r.total_amount_kurus,
        r.doc_type,
        r.photo_local_path,
        r.photo_url,
        COUNT(e.id) AS line_count,
        COALESCE(SUM(CASE WHEN COALESCE(p.is_weighted, 0) = 0 THEN e.quantity ELSE 0 END), 0) AS total_quantity,
        COALESCE(SUM(CASE WHEN p.is_weighted = 1 THEN e.quantity ELSE 0 END), 0) AS total_weight_grams,
        COALESCE(SUM(
          CASE WHEN p.is_weighted = 1
            THEN (e.quantity * e.unit_purchase_price_kurus + 500) / 1000
            ELSE e.quantity * e.unit_purchase_price_kurus
          END
        ), 0) AS computed_total_kurus
      FROM receipts r
      LEFT JOIN stock_entries e ON e.receipt_id = r.id
      LEFT JOIN products p ON p.barcode = e.barcode
      WHERE COALESCE(r.is_deleted, 0) = 0
      GROUP BY r.id
      ORDER BY r.receipt_date DESC, r.rowid DESC
    ''');

    // Fatura belgelerinin KDV tutarlarını satırlardan hesapla (fişlerde KDV 0'dır).
    final invoiceVatRows = await _appDb.db.rawQuery('''
      SELECT
        e.receipt_id,
        e.quantity,
        e.unit_purchase_price_kurus,
        e.vat_rate,
        COALESCE(p.is_weighted, 0) AS is_weighted
      FROM stock_entries e
      JOIN receipts r ON r.id = e.receipt_id
      LEFT JOIN products p ON p.barcode = e.barcode
      WHERE r.doc_type = 'invoice'
        AND COALESCE(r.is_deleted, 0) = 0
    ''');
    final vatByReceiptId = <String, int>{};
    for (final m in invoiceVatRows) {
      final rid = m['receipt_id'] as String;
      final qty = (m['quantity'] as num).toInt();
      final unit = (m['unit_purchase_price_kurus'] as num).toInt();
      final vatRate = (m['vat_rate'] as num?)?.toInt() ?? 1;
      final isWeighted = ((m['is_weighted'] as int?) ?? 0) == 1;
      final gross = isWeighted ? ScaleBarcode.lineTotalKurus(qty, unit) : qty * unit;
      final vat = Money.vatFromGross(gross, vatRate);
      vatByReceiptId[rid] = (vatByReceiptId[rid] ?? 0) + vat;
    }

    final q = query?.trim() ?? '';
    final folded = foldForSearch(q);
    final results = <ReceiptSummary>[];
    for (final m in rows) {
      final receipt = Receipt.fromMap(m);
      if (docType != null && receipt.docType != docType) continue;
      if (year != null &&
          month != null &&
          (receipt.receiptDate.year != year || receipt.receiptDate.month != month)) {
        continue;
      }
      if (folded.isNotEmpty) {
        final matchSupplier = foldForSearch(receipt.supplierName).contains(folded);
        final matchNo = receipt.receiptNo != null && foldForSearch(receipt.receiptNo!).contains(folded);
        if (!matchSupplier && !matchNo) continue;
      }
      results.add(ReceiptSummary(
        receipt: receipt,
        lineCount: m['line_count'] as int,
        totalQuantity: m['total_quantity'] as int,
        totalWeightGrams: (m['total_weight_grams'] as num?)?.toInt() ?? 0,
        computedTotalKurus: m['computed_total_kurus'] as int,
        totalVatKurus: receipt.isInvoice ? (vatByReceiptId[receipt.id] ?? 0) : 0,
      ));
      if (results.length >= limit) break;
    }
    return results;
  }

  /// Kayıt bulunan tüm (yıl, ay) çiftlerini en yeniden eskiye döndürür.
  Future<List<({int year, int month})>> listAvailableMonths() async {
    final rows = await _appDb.db.rawQuery(
      'SELECT receipt_date FROM receipts WHERE COALESCE(is_deleted, 0) = 0',
    );
    final set = <({int year, int month})>{};
    for (final r in rows) {
      final d = DateTime.parse(r['receipt_date'] as String).toLocal();
      set.add((year: d.year, month: d.month));
    }
    final list = set.toList()
      ..sort((a, b) {
        final y = b.year.compareTo(a.year);
        return y != 0 ? y : b.month.compareTo(a.month);
      });
    return list;
  }

  /// Faturalarda (`doc_type = 'invoice'`) ödenen toplam KDV ve oran kırılımını döndürür.
  /// [year] ve [month] verilirse yalnızca o aydaki faturaları toplar.
  Future<InvoiceVatSummary> getInvoiceVatSummary({int? year, int? month}) async {
    final invoiceRows = await _appDb.db.rawQuery(
      "SELECT id, receipt_date FROM receipts WHERE doc_type = 'invoice' AND COALESCE(is_deleted, 0) = 0",
    );
    final matchingIds = <String>{};
    for (final r in invoiceRows) {
      final d = DateTime.parse(r['receipt_date'] as String).toLocal();
      if (year != null && month != null && (d.year != year || d.month != month)) {
        continue;
      }
      matchingIds.add(r['id'] as String);
    }
    if (matchingIds.isEmpty) {
      return const InvoiceVatSummary(
        invoiceCount: 0,
        totalGrossKurus: 0,
        totalVatKurus: 0,
        vatByRate: {},
      );
    }

    final rows = await _appDb.db.rawQuery('''
      SELECT
        e.receipt_id,
        e.quantity,
        e.unit_purchase_price_kurus,
        e.vat_rate,
        COALESCE(p.is_weighted, 0) AS is_weighted
      FROM stock_entries e
      JOIN receipts r ON r.id = e.receipt_id
      LEFT JOIN products p ON p.barcode = e.barcode
      WHERE r.doc_type = 'invoice'
    ''');
    var totalGross = 0;
    var totalVat = 0;
    final vatByRate = <int, int>{};
    for (final m in rows) {
      if (!matchingIds.contains(m['receipt_id'] as String)) continue;
      final qty = (m['quantity'] as num).toInt();
      final unit = (m['unit_purchase_price_kurus'] as num).toInt();
      final vatRate = (m['vat_rate'] as num?)?.toInt() ?? 1;
      final isWeighted = ((m['is_weighted'] as int?) ?? 0) == 1;
      final gross = isWeighted ? ScaleBarcode.lineTotalKurus(qty, unit) : qty * unit;
      final vat = Money.vatFromGross(gross, vatRate);
      totalGross += gross;
      totalVat += vat;
      if (vat > 0) {
        vatByRate[vatRate] = (vatByRate[vatRate] ?? 0) + vat;
      }
    }
    return InvoiceVatSummary(
      invoiceCount: matchingIds.length,
      totalGrossKurus: totalGross,
      totalVatKurus: totalVat,
      vatByRate: vatByRate,
    );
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
        e.expiry_date,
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

  /// Onaylanmış fiş/faturanın fotoğrafını günceller (veya kaldırır) ve senkronizasyona işaretler.
  Future<void> updateReceiptPhoto(String receiptId, String? localPath) async {
    await _appDb.db.update(
      'receipts',
      {
        'photo_local_path': localPath,
        'photo_url': null,
        'is_dirty': 1,
      },
      where: 'id = ?',
      whereArgs: [receiptId],
    );
  }

  /// Onaylanmış fiş/faturanın başlık bilgilerini (tedarikçi, tarih, no, tür, dip toplam) günceller.
  Future<void> updateReceiptHeader(Receipt updated) async {
    await _appDb.db.transaction((txn) async {
      final existing = await txn.query(
        'receipts',
        columns: ['doc_type'],
        where: 'id = ?',
        whereArgs: [updated.id],
      );
      if (existing.isEmpty) {
        throw StateError('Belge bulunamadı: ${updated.id}');
      }
      final wasInvoice =
          ReceiptType.fromDb(existing.first['doc_type'] as String?) == ReceiptType.invoice;

      await txn.update(
        'receipts',
        {
          'supplier_name': updated.supplierName,
          'receipt_no': updated.receiptNo,
          'receipt_date': updated.receiptDate.toIso8601String(),
          'total_amount_kurus': updated.totalAmountKurus,
          'doc_type': updated.docType.dbValue,
          'is_dirty': 1,
        },
        where: 'id = ?',
        whereArgs: [updated.id],
      );
      if (!updated.isInvoice) {
        await txn.update(
          'stock_entries',
          {'vat_rate': 0, 'is_dirty': 1},
          where: 'receipt_id = ? AND vat_rate != 0',
          whereArgs: [updated.id],
        );
      } else if (!wasInvoice && updated.isInvoice) {
        // Fiş -> Fatura geçişinde KDV'siz (0) satırlara ilgili ürünün varsayılan KDV oranını uygula.
        await txn.rawUpdate(
          '''UPDATE stock_entries
             SET vat_rate = COALESCE(
                   (SELECT p.vat_rate FROM products p WHERE p.barcode = stock_entries.barcode),
                   1
                 ),
                 is_dirty = 1
             WHERE receipt_id = ? AND vat_rate = 0''',
          [updated.id],
        );
      }
    });
  }

  /// Onaylanmış fiş/faturadaki bir satırı düzeltir ve miktar farkını atomik olarak stoğa yansıtır.
  /// Düzeltilen satır ürünün en son alış kaydıysa, ürün kartındaki güncel alış fiyatını da günceller.
  Future<void> updateEntry(StockEntry updated) async {
    if (updated.quantity <= 0) {
      throw ArgumentError('Miktar 0\'dan büyük olmalıdır.');
    }
    final nowUtc = TrustedClock.now().toUtc().toIso8601String();
    await _appDb.db.transaction((txn) async {
      final existingRows = await txn.query(
        'stock_entries',
        where: 'id = ?',
        whereArgs: [updated.id],
      );
      if (existingRows.isEmpty) {
        throw StateError('Satır bulunamadı: ${updated.id}');
      }
      final oldQty = (existingRows.first['quantity'] as num).toInt();
      final barcode = existingRows.first['barcode'] as String;
      final receiptId = existingRows.first['receipt_id'] as String;
      final delta = updated.quantity - oldQty;

      await txn.update(
        'stock_entries',
        {
          'quantity': updated.quantity,
          'unit_purchase_price_kurus': updated.unitPurchasePriceKurus,
          'vat_rate': updated.vatRate,
          'expiry_date': StockEntry.formatDateOnly(updated.expiryDate),
          'is_dirty': 1,
        },
        where: 'id = ?',
        whereArgs: [updated.id],
      );
      if (delta != 0) {
        final prodCount = await txn.rawUpdate(
          'UPDATE products SET current_stock = current_stock + ? WHERE barcode = ?',
          [delta, barcode],
        );
        if (prodCount != 1) {
          throw StateError('Ürün bulunamadı: $barcode');
        }
      }

      // Düzeltilen satır ürünün en son aktif alış kaydıysa ürün kartındaki alış fiyatını da senkron tut.
      if (updated.unitPurchasePriceKurus > 0) {
        final latestRows = await txn.rawQuery('''
          SELECT e.id
          FROM stock_entries e
          JOIN receipts r ON r.id = e.receipt_id
          WHERE e.barcode = ? AND COALESCE(r.is_deleted, 0) = 0
          ORDER BY r.receipt_date DESC, e.rowid DESC
          LIMIT 1
        ''', [barcode]);
        if (latestRows.isNotEmpty && latestRows.first['id'] == updated.id) {
          final recRows = await txn.query(
            'receipts',
            columns: ['doc_type'],
            where: 'id = ?',
            whereArgs: [receiptId],
          );
          final prodRows = await txn.query(
            'products',
            columns: ['vat_rate'],
            where: 'barcode = ?',
            whereArgs: [barcode],
          );
          if (prodRows.isNotEmpty) {
            final isInvoice = recRows.isNotEmpty &&
                ReceiptType.fromDb(recRows.first['doc_type'] as String?) == ReceiptType.invoice;
            final productVat = (prodRows.first['vat_rate'] as num?)?.toInt() ?? 1;
            final effectiveVat = isInvoice ? updated.vatRate : productVat;
            final netPurchaseKurus =
                Money.netFromGross(updated.unitPurchasePriceKurus, effectiveVat);
            await txn.rawUpdate(
              '''UPDATE products
                 SET purchase_price_kurus = ?,
                     updated_at = ?,
                     is_dirty = 1
                 WHERE barcode = ?''',
              [netPurchaseKurus, nowUtc, barcode],
            );
          }
        }
      }
    });
  }

  /// Tek bir belgenin güncel özet bilgisini döndürür.
  Future<ReceiptSummary?> getSummaryById(String receiptId) async {
    final all = await listReceipts(limit: 10000);
    for (final s in all) {
      if (s.receipt.id == receiptId) return s;
    }
    return null;
  }

  /// SKT (son kullanma tarihi) girilmiş tüm alış partilerini en yakın tarihten başlayarak listeler.
  Future<List<ExpiringBatchRecord>> listExpiringBatches({int? maxDaysFromNow}) async {
    final rows = await _appDb.db.rawQuery('''
      SELECT
        e.id AS entry_id,
        e.barcode,
        e.quantity AS batch_qty,
        e.expiry_date,
        p.name AS product_name,
        COALESCE(p.is_weighted, 0) AS is_weighted,
        p.current_stock,
        r.supplier_name,
        r.receipt_date
      FROM stock_entries e
      JOIN products p ON p.barcode = e.barcode
      JOIN receipts r ON r.id = e.receipt_id
      WHERE e.expiry_date IS NOT NULL
        AND e.expiry_date != ''
        AND p.is_active = 1
        AND COALESCE(r.is_deleted, 0) = 0
      ORDER BY e.expiry_date ASC, p.name COLLATE NOCASE
    ''');

    final today = TrustedClock.now();
    final todayOnly = DateTime(today.year, today.month, today.day);
    final results = <ExpiringBatchRecord>[];
    for (final m in rows) {
      final exp = DateTime.tryParse(m['expiry_date'] as String);
      if (exp == null) continue;
      final daysLeft = DateTime(exp.year, exp.month, exp.day).difference(todayOnly).inDays;
      if (maxDaysFromNow != null && daysLeft > maxDaysFromNow) continue;
      results.add(ExpiringBatchRecord(
        entryId: m['entry_id'] as String,
        barcode: m['barcode'] as String,
        productName: m['product_name'] as String,
        isWeighted: ((m['is_weighted'] as int?) ?? 0) == 1,
        currentStock: (m['current_stock'] as num).toInt(),
        batchQuantity: (m['batch_qty'] as num).toInt(),
        expiryDate: exp,
        supplierName: m['supplier_name'] as String,
        receiptDate: DateTime.parse(m['receipt_date'] as String).toLocal(),
      ));
    }
    return results;
  }

  /// Tedarikçi bazında alım toplamlarını en yüksek tutardan başlayarak döndürür.
  /// [year] ve [month] verilirse yalnızca o aydaki fiş/faturaları özetler.
  Future<List<SupplierSummary>> listSupplierSummaries({int? year, int? month}) async {
    final rows = await _appDb.db.rawQuery('''
      SELECT supplier_name, receipt_date, total_amount_kurus, doc_type
      FROM receipts
      WHERE COALESCE(is_deleted, 0) = 0
      ORDER BY receipt_date DESC, rowid DESC
    ''');

    final byKey = <String, ({
      String displayName,
      int receiptCount,
      int invoiceCount,
      int totalAmountKurus,
      DateTime lastDate,
    })>{};

    for (final m in rows) {
      final date = DateTime.parse(m['receipt_date'] as String).toLocal();
      if (year != null && month != null && (date.year != year || date.month != month)) {
        continue;
      }
      final rawName = (m['supplier_name'] as String).trim();
      final key = foldForSearch(rawName);
      final amount = (m['total_amount_kurus'] as num).toInt();
      final isInv = ReceiptType.fromDb(m['doc_type'] as String?) == ReceiptType.invoice;

      final prev = byKey[key];
      if (prev == null) {
        byKey[key] = (
          displayName: rawName,
          receiptCount: isInv ? 0 : 1,
          invoiceCount: isInv ? 1 : 0,
          totalAmountKurus: amount,
          lastDate: date,
        );
      } else {
        byKey[key] = (
          displayName: prev.displayName,
          receiptCount: prev.receiptCount + (isInv ? 0 : 1),
          invoiceCount: prev.invoiceCount + (isInv ? 1 : 0),
          totalAmountKurus: prev.totalAmountKurus + amount,
          lastDate: date.isAfter(prev.lastDate) ? date : prev.lastDate,
        );
      }
    }

    final list = [
      for (final v in byKey.values)
        SupplierSummary(
          supplierName: v.displayName,
          receiptCount: v.receiptCount,
          invoiceCount: v.invoiceCount,
          totalAmountKurus: v.totalAmountKurus,
          lastReceiptDate: v.lastDate,
        ),
    ]..sort((a, b) => b.totalAmountKurus.compareTo(a.totalAmountKurus));
    return list;
  }

  /// Onaylanmış bir fiş/faturayı siler (soft-delete) ve belgedeki tüm ürün
  /// stoklarını TEK SQLite transaction içinde geri düşer.
  /// Zaten silinmişse tekrar stok düşmez (idempotent).
  Future<bool> deleteReceipt(String receiptId) async {
    final nowUtc = TrustedClock.now().toUtc().toIso8601String();
    return _appDb.db.transaction((txn) async {
      final rows = await txn.query('receipts', where: 'id = ?', whereArgs: [receiptId]);
      if (rows.isEmpty) throw StateError('Belge bulunamadı: $receiptId');
      if (((rows.first['is_deleted'] as int?) ?? 0) == 1) return false;

      final entries = await txn.query(
        'stock_entries',
        where: 'receipt_id = ?',
        whereArgs: [receiptId],
      );
      final affectedBarcodes = <String>{};
      for (final e in entries) {
        final barcode = e['barcode'] as String;
        affectedBarcodes.add(barcode);
        await txn.rawUpdate(
          'UPDATE products SET current_stock = current_stock - ? WHERE barcode = ?',
          [(e['quantity'] as num).toInt(), barcode],
        );
      }

      await txn.update(
        'receipts',
        {'is_deleted': 1, 'is_dirty': 1},
        where: 'id = ?',
        whereArgs: [receiptId],
      );

      // Silinen fiş ürünün en son alış kaydıysa güncel alış fiyatını bir önceki aktif fişe geri çek.
      for (final barcode in affectedBarcodes) {
        final prevRows = await txn.rawQuery('''
          SELECT e.unit_purchase_price_kurus, e.vat_rate, r.doc_type
          FROM stock_entries e
          JOIN receipts r ON r.id = e.receipt_id
          WHERE e.barcode = ? AND COALESCE(r.is_deleted, 0) = 0
          ORDER BY r.receipt_date DESC, e.rowid DESC
          LIMIT 1
        ''', [barcode]);
        if (prevRows.isEmpty) continue;
        final prevGross = (prevRows.first['unit_purchase_price_kurus'] as num).toInt();
        if (prevGross <= 0) continue;
        final prodRows = await txn.query(
          'products',
          columns: ['vat_rate'],
          where: 'barcode = ?',
          whereArgs: [barcode],
        );
        if (prodRows.isEmpty) continue;
        final isInvoice =
            ReceiptType.fromDb(prevRows.first['doc_type'] as String?) == ReceiptType.invoice;
        final productVat = (prodRows.first['vat_rate'] as num?)?.toInt() ?? 1;
        final entryVat = (prevRows.first['vat_rate'] as num?)?.toInt() ?? productVat;
        final effectiveVat = isInvoice ? entryVat : productVat;
        final netPurchaseKurus = Money.netFromGross(prevGross, effectiveVat);
        await txn.rawUpdate(
          '''UPDATE products
             SET purchase_price_kurus = ?,
                 updated_at = ?,
                 is_dirty = 1
             WHERE barcode = ?''',
          [netPurchaseKurus, nowUtc, barcode],
        );
      }
      return true;
    });
  }
}
