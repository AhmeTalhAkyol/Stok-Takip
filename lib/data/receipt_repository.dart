import '../core/money.dart';
import '../core/scale_barcode.dart';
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

  /// Kaydedilen fiş/faturaları en yeniden eskiye listeler.
  /// [query] verilirse tedarikçi adı veya fiş/fatura no üzerinde Türkçe duyarsız arama yapar.
  /// [docType] verilirse yalnızca Fiş veya yalnızca Fatura belgelerini döndürür.
  Future<List<ReceiptSummary>> listReceipts({
    String? query,
    ReceiptType? docType,
    int limit = 100,
  }) async {
    final rows = await _appDb.db.rawQuery('''
      SELECT
        r.id,
        r.supplier_name,
        r.receipt_no,
        r.receipt_date,
        r.total_amount_kurus,
        r.doc_type,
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
        totalVatKurus: receipt.isInvoice ? (vatByReceiptId[receipt.id] ?? 0) : 0,
      ));
      if (results.length >= limit) break;
    }
    return results;
  }

  /// Tüm faturalarda (`doc_type = 'invoice'`) ödenen toplam KDV ve oran kırılımını döndürür.
  Future<InvoiceVatSummary> getInvoiceVatSummary() async {
    final countRow = await _appDb.db.rawQuery(
      "SELECT COUNT(*) AS c, COALESCE(SUM(total_amount_kurus), 0) AS total FROM receipts WHERE doc_type = 'invoice'",
    );
    final invoiceCount = (countRow.first['c'] as num).toInt();
    final rows = await _appDb.db.rawQuery('''
      SELECT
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
      invoiceCount: invoiceCount,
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
