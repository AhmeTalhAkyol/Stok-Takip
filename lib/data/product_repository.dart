import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';

import '../core/money.dart';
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

  /// Barkodsuz ürünler için çakışmayan sıralı mağaza içi kod üretir (200001, 200002, ...).
  /// `20` öneki GS1 mağaza içi (in-store) standardına uygundur ve 27/28/29 terazi
  /// barkodlarıyla çakışmaz.
  Future<String> nextInternalBarcode() async {
    final rows = await _db.rawQuery(
      "SELECT barcode FROM products WHERE barcode LIKE '20%'",
    );
    final existing = <String>{};
    var maxNum = 200000;
    final pattern = RegExp(r'^20\d{4}$');
    for (final r in rows) {
      final bc = r['barcode'] as String;
      existing.add(bc);
      if (pattern.hasMatch(bc)) {
        final n = int.tryParse(bc);
        if (n != null && n > maxNum) maxNum = n;
      }
    }
    var candidate = maxNum + 1;
    while (existing.contains('$candidate')) {
      candidate++;
    }
    return '$candidate';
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

  Future<void> update(Product product, {String? oldBarcode}) async {
    final nowUtc = TrustedClock.now().toUtc().toIso8601String();
    final previousBarcode = oldBarcode ?? product.barcode;
    if (previousBarcode == product.barcode) {
      await _db.update(
        'products',
        {
          ...(product.toMap()..remove('current_stock')), // stok yalnızca fiş/satış/düzeltme ile değişir
          'updated_at': nowUtc,
          'is_dirty': 1,
        },
        where: 'barcode = ?',
        whereArgs: [product.barcode],
      );
      return;
    }

    final newBarcode = product.barcode.trim();
    if (newBarcode.isEmpty) {
      throw ArgumentError('Yeni barkod boş olamaz.');
    }

    await _db.transaction((txn) async {
      final conflict = await txn.query(
        'products',
        columns: ['barcode'],
        where: 'barcode = ?',
        whereArgs: [newBarcode],
      );
      if (conflict.isNotEmpty) {
        throw StateError('Bu barkod zaten başka bir üründe kayıtlı: $newBarcode');
      }

      final existingRows = await txn.query(
        'products',
        columns: ['current_stock'],
        where: 'barcode = ?',
        whereArgs: [previousBarcode],
      );
      if (existingRows.isEmpty) {
        throw StateError('Ürün bulunamadı: $previousBarcode');
      }
      final currentStock = (existingRows.first['current_stock'] as num).toInt();

      // Foreign key kısıtlarını bozmadan yeni barkodu ekle, bağlı hareketleri taşı, eskisini sil.
      await txn.insert(
        'products',
        {
          ...product.toMap(),
          'barcode': newBarcode,
          'current_stock': currentStock,
          'updated_at': nowUtc,
          'is_dirty': 1,
        },
        conflictAlgorithm: ConflictAlgorithm.abort,
      );
      await txn.update(
        'stock_entries',
        {'barcode': newBarcode, 'is_dirty': 1},
        where: 'barcode = ?',
        whereArgs: [previousBarcode],
      );
      await txn.update(
        'sale_items',
        {'barcode': newBarcode, 'is_dirty': 1},
        where: 'barcode = ?',
        whereArgs: [previousBarcode],
      );
      await txn.update(
        'stock_adjustments',
        {'barcode': newBarcode},
        where: 'barcode = ?',
        whereArgs: [previousBarcode],
      );
      // Eski barkodu silmek yerine pasife al ve is_dirty=1 işaretle:
      // Supabase'de DELETE yasak olduğu için eski barkod bulutta da is_active=false
      // olur ve diğer telefonlara senkronize edildiğinde geri dirilmez.
      await txn.update(
        'products',
        {
          'is_active': 0,
          'current_stock': 0,
          'updated_at': nowUtc,
          'is_dirty': 1,
        },
        where: 'barcode = ?',
        whereArgs: [previousBarcode],
      );
    });
  }

  Future<LastPurchase?> lastPurchase(String barcode, {DatabaseExecutor? executor}) async {
    final rows = await (executor ?? _db).rawQuery('''
      SELECT r.receipt_date AS d, e.quantity AS q, e.unit_purchase_price_kurus AS p
      FROM stock_entries e JOIN receipts r ON r.id = e.receipt_id
      WHERE e.barcode = ? AND COALESCE(r.is_deleted, 0) = 0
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
      WHERE e.barcode = ? AND COALESCE(r.is_deleted, 0) = 0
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
      WHERE COALESCE(r.is_deleted, 0) = 0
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

  /// Manuel sayım / fire / stok düzeltme: mevcut stoğu [newStock] değerine günceller
  /// ve farkı (`delta`) `stock_adjustments` geçmiş tablosuna kaydeder.
  /// [reason] tamamen opsiyoneldir.
  Future<int> adjustStock({
    required String barcode,
    required int newStock,
    String? reason,
  }) async {
    final nowIso = TrustedClock.now().toIso8601String();
    const uuid = Uuid();
    return _db.transaction((txn) async {
      final rows = await txn.query(
        'products',
        columns: ['current_stock'],
        where: 'barcode = ?',
        whereArgs: [barcode],
      );
      if (rows.isEmpty) throw StateError('Ürün bulunamadı: $barcode');
      final current = (rows.first['current_stock'] as num).toInt();
      final delta = newStock - current;
      if (delta == 0) return 0;

      await txn.update(
        'products',
        {'current_stock': newStock},
        where: 'barcode = ?',
        whereArgs: [barcode],
      );
      await txn.insert('stock_adjustments', {
        'id': uuid.v4(),
        'barcode': barcode,
        'delta': delta,
        'reason': (reason ?? '').trim(),
        'created_at': nowIso,
      });
      return delta;
    });
  }

  /// Stok düzeltme geçmişini en yeniden eskiye listeler.
  Future<List<StockAdjustmentRecord>> listStockAdjustments({
    String? barcode,
    int limit = 200,
  }) async {
    final rows = await _db.rawQuery('''
      SELECT
        sa.id,
        sa.barcode,
        sa.delta,
        sa.reason,
        sa.created_at,
        p.name AS product_name,
        COALESCE(p.is_weighted, 0) AS is_weighted
      FROM stock_adjustments sa
      JOIN products p ON p.barcode = sa.barcode
      ${barcode == null ? '' : 'WHERE sa.barcode = ?'}
      ORDER BY sa.created_at DESC, sa.rowid DESC
      LIMIT ?
    ''', [
      ?barcode,
      limit,
    ]);
    return [
      for (final r in rows)
        StockAdjustmentRecord(
          id: r['id'] as String,
          barcode: r['barcode'] as String,
          productName: r['product_name'] as String,
          isWeighted: ((r['is_weighted'] as int?) ?? 0) == 1,
          delta: (r['delta'] as num).toInt(),
          reason: (r['reason'] as String?) ?? '',
          createdAt: DateTime.parse(r['created_at'] as String).toLocal(),
        ),
    ];
  }

  /// Toplu fiyat güncelleme için yeni KDV dahil ve KDV hariç satış fiyatını hesaplar.
  /// Satış fiyatı 0 olan ürünler değiştirilmez.
  static ({int newGrossKurus, int newNetKurus}) computeBulkSellingPrice(
    Product product, {
    required double percentChange,
    int? roundToKurus,
  }) {
    if (product.sellingPriceKurus <= 0) {
      return (newGrossKurus: 0, newNetKurus: 0);
    }
    final oldGross = product.sellingPriceWithVatKurus;
    var newGross = (oldGross * (1.0 + percentChange / 100.0)).round();
    if (newGross < 0) newGross = 0;
    if (roundToKurus != null && roundToKurus > 0 && newGross > 0) {
      newGross = ((newGross + roundToKurus ~/ 2) ~/ roundToKurus) * roundToKurus;
    }
    final newNet = Money.netFromGross(newGross, product.vatRate);
    return (newGrossKurus: newGross, newNetKurus: newNet);
  }

  /// Filtreye uyan ürünlerin satış fiyatını yüzde oranında toplu günceller.
  /// Tüm güncellemeler tek transaction içinde yapılır ve bulut senkronizasyonu için işaretlenir.
  Future<int> bulkUpdateSellingPrice({
    String query = '',
    required double percentChange,
    bool includeInactive = false,
    int? roundToKurus,
  }) async {
    if (percentChange == 0) return 0;
    final matches = await listAll(query: query, includeInactive: includeInactive);
    final nowUtc = TrustedClock.now().toUtc().toIso8601String();
    var updatedCount = 0;

    await _db.transaction((txn) async {
      for (final item in matches) {
        final p = item.product;
        if (p.sellingPriceKurus <= 0) continue;
        final calc = computeBulkSellingPrice(
          p,
          percentChange: percentChange,
          roundToKurus: roundToKurus,
        );
        if (calc.newNetKurus == p.sellingPriceKurus) continue;
        await txn.update(
          'products',
          {
            'selling_price_kurus': calc.newNetKurus,
            'updated_at': nowUtc,
            'is_dirty': 1,
          },
          where: 'barcode = ?',
          whereArgs: [p.barcode],
        );
        updatedCount++;
      }
    });
    return updatedCount;
  }
}
