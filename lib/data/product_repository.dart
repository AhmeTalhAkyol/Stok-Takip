import 'package:sqflite/sqflite.dart';

import '../core/text_fold.dart';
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
  Future<void> insert(Product product) =>
      _db.insert('products', product.toMap(), conflictAlgorithm: ConflictAlgorithm.abort);

  Future<void> update(Product product) => _db.update(
        'products',
        product.toMap()..remove('current_stock'), // stok yalnızca fişle değişir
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
    return LastPurchase(DateTime.parse(r['d'] as String), r['q'] as int, r['p'] as int);
  }

  /// Ad (içeren) veya barkod (içeren) ile arama. Tam barkod eşleşmesi öne çıkar.
  Future<List<ProductSearchResult>> search(String query, {int limit = 50}) async {
    final q = query.trim();
    if (q.isEmpty) return [];
    // Türkçe karakter duyarsız arama için ad filtresi Dart tarafında yapılır.
    final folded = foldForSearch(q);
    final rows = await _db.query('products', where: 'is_active = 1');
    final matches = rows.map(Product.fromMap).where((p) =>
        p.barcode.contains(q) || foldForSearch(p.name).contains(folded)).toList()
      ..sort((a, b) {
        final ea = a.barcode == q ? 0 : 1;
        final eb = b.barcode == q ? 0 : 1;
        if (ea != eb) return ea - eb;
        return foldForSearch(a.name).compareTo(foldForSearch(b.name));
      });
    final results = <ProductSearchResult>[];
    for (final product in matches.take(limit)) {
      results.add(ProductSearchResult(product, await lastPurchase(product.barcode)));
    }
    return results;
  }
}
