import 'package:sqflite/sqflite.dart';

import '../core/scale_barcode.dart';
import '../core/text_fold.dart';
import '../core/trusted_clock.dart';
import '../domain/models.dart';
import 'app_database.dart';

class ProductRepository {
  ProductRepository(this._appDb);
  final AppDatabase _appDb;
  Database get _db => _appDb.db;

  Future<Product?> getByBarcode(String barcode) async {
    final rows = await _db.query('products', where: 'barcode = ?', whereArgs: [barcode]);
    return rows.isEmpty ? null : Product.fromMap(rows.first);
  }

  /// Yeni ürün ekler; barkod zaten varsa hata fırlatır.
  Future<void> insert(Product product) => _db.insert(
        'products',
        {
          ...product.toMap(),
          'updated_at': TrustedClock.now().toUtc().toIso8601String(),
          'is_dirty': 1,
        },
        conflictAlgorithm: ConflictAlgorithm.abort,
      );

  Future<void> update(Product product) => _db.update(
        'products',
        {
          ...(product.toMap()..remove('current_stock')), // stok yalnızca fiş/satış/düzeltme ile değişir
          'updated_at': TrustedClock.now().toUtc().toIso8601String(),
          'is_dirty': 1,
        },
        where: 'barcode = ?',
        whereArgs: [product.barcode],
      );

  Future<LastPurchase?> lastPurchase(String barcode, {DatabaseExecutor? executor}) async {
    final rows = await (executor ?? _db).rawQuery('''
      SELECT r.receipt_date AS d, e.quantity AS q, e.unit_purchase_price_kurus AS p
      FROM stock_entries e JOIN receipts r ON r.id = e.receipt_id
      WHERE e.barcode = ?
      ORDER BY r.receipt_date DESC, e.rowid DESC
      LIMIT 1''', [barcode]);
    if (rows.isEmpty) return null;
    final r = rows.first;
    return LastPurchase(
      DateTime.parse(r['d'] as String).toLocal(),
      r['q'] as int,
      r['p'] as int,
    );
  }

  /// Ürünün tüm geçmiş alış fiyatlarını eskiden yeniye kronolojik döndürür.
  /// Her satır kendi fiş/fatura anındaki sabit alış fiyatını korur.
  Future<List<PurchaseHistoryPoint>> purchaseHistory(String barcode) async {
    final rows = await _db.rawQuery('''
      SELECT
        r.id AS receipt_id,
        r.receipt_date AS receipt_date,
        r.supplier_name AS supplier_name,
        r.receipt_no AS receipt_no,
        r.doc_type AS doc_type,
        e.quantity AS quantity,
        e.unit_purchase_price_kurus AS unit_price,
        e.vat_rate AS vat_rate,
        COALESCE(p.is_weighted, 0) AS is_weighted
      FROM stock_entries e
      JOIN receipts r ON r.id = e.receipt_id
      LEFT JOIN products p ON p.barcode = e.barcode
      WHERE e.barcode = ?
      ORDER BY r.receipt_date ASC, e.rowid ASC
    ''', [barcode]);
    return [
      for (final r in rows)
        PurchaseHistoryPoint(
          receiptId: r['receipt_id'] as String,
          date: DateTime.parse(r['receipt_date'] as String).toLocal(),
          supplierName: r['supplier_name'] as String,
          receiptNo: r['receipt_no'] as String?,
          docType: ReceiptType.fromDb(r['doc_type'] as String?),
          quantity: (r['quantity'] as num).toInt(),
          unitPriceKurus: (r['unit_price'] as num).toInt(),
          vatRate: (r['vat_rate'] as num?)?.toInt() ?? 1,
          isWeighted: ((r['is_weighted'] as int?) ?? 0) == 1,
        ),
    ];
  }

  /// Ad (içeren) veya barkod (içeren) ile arama. Tam barkod eşleşmesi öne çıkar.
  Future<List<ProductSearchResult>> search(String query, {int limit = 50}) async {
    final q = query.trim();
    if (q.isEmpty) return [];
    return listAll(query: q, includeInactive: false, limit: limit);
  }

  /// Tüm ürünleri (veya aramaya uyanları) listeler.
  /// [includeInactive] true ise pasif ürünler de dahil edilir.
  /// [limit] null ise eşleşen tüm ürünler döndürülür.
  Future<List<ProductSearchResult>> listAll({
    String query = '',
    bool includeInactive = false,
    int? limit,
  }) async {
    final q = query.trim();
    // Terazi etiketi okutulduysa (ör. 2701402010120) 7 haneli ürün anahtarını (2701402) da ara.
    final scale = ScaleBarcode.tryParse(q);
    final effectiveBarcode = scale?.productKey ?? q;
    final folded = foldForSearch(q);
    final tokens = folded.isEmpty
        ? const <String>[]
        : folded.split(RegExp(r'\s+')).where((t) => t.isNotEmpty).toList();
    final rows = await _db.query(
      'products',
      where: includeInactive ? null : 'is_active = 1',
    );
    final matches = rows.map(Product.fromMap).where((p) {
      if (q.isEmpty) return true;
      if (p.barcode.contains(q) || (scale != null && p.barcode == effectiveBarcode)) {
        return true;
      }
      final foldedName = foldForSearch(p.name);
      return tokens.every((t) => foldedName.contains(t) || p.barcode.contains(t));
    }).toList()
      ..sort((a, b) {
        if (q.isNotEmpty) {
          final ea = a.barcode == effectiveBarcode ? 0 : 1;
          final eb = b.barcode == effectiveBarcode ? 0 : 1;
          if (ea != eb) return ea - eb;
        }
        if (a.isActive != b.isActive) return a.isActive ? -1 : 1;
        return foldForSearch(a.name).compareTo(foldForSearch(b.name));
      });

    // N+1 sorgusunu önlemek için tüm son alışları tek sorguda çekip barkoda göre eşle.
    final lastRows = await _db.rawQuery('''
      SELECT e.barcode, r.receipt_date AS d, e.quantity AS q, e.unit_purchase_price_kurus AS p
      FROM stock_entries e JOIN receipts r ON r.id = e.receipt_id
      ORDER BY r.receipt_date DESC, e.rowid DESC
    ''');
    final lastByBarcode = <String, LastPurchase>{};
    for (final r in lastRows) {
      final b = r['barcode'] as String;
      lastByBarcode.putIfAbsent(
        b,
        () => LastPurchase(
          DateTime.parse(r['d'] as String).toLocal(),
          r['q'] as int,
          r['p'] as int,
        ),
      );
    }

    final iterable = limit == null ? matches : matches.take(limit);
    return [
      for (final product in iterable)
        ProductSearchResult(product, lastByBarcode[product.barcode]),
    ];
  }
}
