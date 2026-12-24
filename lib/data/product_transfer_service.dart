import 'dart:convert';
import 'dart:typed_data';

import 'package:excel/excel.dart';
import 'package:sqflite/sqflite.dart';

import '../core/csv_codec.dart';
import '../core/money.dart';
import '../core/text_fold.dart';
import '../domain/models.dart';
import 'app_database.dart';

enum ImportConflictMode { skipExisting, updateExisting }

class ProductImportPlan {
  const ProductImportPlan({
    required this.products,
    required this.errors,
  });

  final List<Product> products;
  final List<String> errors;
}

class ProductImportPreview {
  const ProductImportPreview({
    required this.plan,
    required this.newCount,
    required this.existingCount,
  });

  final ProductImportPlan plan;
  final int newCount;
  final int existingCount;
}

class ProductImportSummary {
  const ProductImportSummary({
    required this.inserted,
    required this.updated,
    required this.skipped,
  });

  final int inserted;
  final int updated;
  final int skipped;
}

class BackupRestoreSummary {
  const BackupRestoreSummary({
    required this.products,
    required this.receipts,
    required this.stockEntries,
  });

  final int products;
  final int receipts;
  final int stockEntries;
}

/// CSV/Excel toplu ürün aktarımı ve tam JSON yedekleme/geri yükleme servisi.
class ProductTransferService {
  ProductTransferService(this._appDb);
  final AppDatabase _appDb;

  ProductImportPlan parseCsvBytes(Uint8List bytes) {
    final text = utf8.decode(bytes, allowMalformed: true);
    final rows = CsvCodec.decode(text);
    return _parseTable(rows);
  }

  ProductImportPlan parseExcelBytes(Uint8List bytes) {
    final excel = Excel.decodeBytes(bytes);
    if (excel.tables.isEmpty) {
      return const ProductImportPlan(products: [], errors: ['Excel dosyasında sayfa bulunamadı.']);
    }
    final sheet = excel.tables.values.first;
    final rows = <List<String>>[];
    for (final rawRow in sheet.rows) {
      final row = rawRow.map(_cellToString).toList();
      if (row.any((c) => c.trim().isNotEmpty)) {
        rows.add(row);
      }
    }
    return _parseTable(rows);
  }

  static String _cellToString(Data? data) {
    final v = data?.value;
    if (v == null) return '';
    return switch (v) {
      TextCellValue(:final value) => value.text ?? '',
      IntCellValue(:final value) => value.toString(),
      DoubleCellValue(:final value) =>
        value == value.truncateToDouble() ? value.toInt().toString() : value.toString(),
      BoolCellValue(:final value) => value ? '1' : '0',
      FormulaCellValue(:final formula) => formula,
      DateCellValue() => v.asDateTimeLocal().toIso8601String(),
      DateTimeCellValue() => v.asDateTimeLocal().toIso8601String(),
      TimeCellValue() => v.toString(),
    };
  }

  ProductImportPlan _parseTable(List<List<String>> rows) {
    if (rows.isEmpty) {
      return const ProductImportPlan(products: [], errors: ['Dosya boş.']);
    }

    final header = rows.first.map((h) => foldForSearch(h.trim())).toList();
    int colOf(List<String> aliases) {
      for (var i = 0; i < header.length; i++) {
        final h = header[i].replaceAll('_', ' ').replaceAll('-', ' ');
        for (final a in aliases) {
          if (h == a || h.contains(a)) return i;
        }
      }
      return -1;
    }

    final barcodeIdx = colOf(['barkod', 'barcode', 'ean', 'urun kodu', 'kod', 'code']);
    final nameIdx = colOf(['urun adi', 'urun', 'name', 'isim', 'ad', 'aciklama']);
    final priceIdx = colOf(['satis fiyati', 'selling price', 'satis', 'fiyat', 'price']);
    final stockIdx = colOf(['mevcut stok', 'current stock', 'stok', 'stock', 'adet']);
    final packIdx = colOf(['koli ici', 'pack size', 'koli', 'paket', 'pack']);

    if (barcodeIdx == -1 || nameIdx == -1) {
      return const ProductImportPlan(
        products: [],
        errors: [
          'Başlık satırında en az "barkod" ve "ad" (veya "urun_adi") sütunları bulunmalı.',
        ],
      );
    }

    final priceIsKurus = priceIdx != -1 && header[priceIdx].contains('kurus');
    final byBarcode = <String, Product>{};
    final errors = <String>[];

    String cell(List<String> row, int idx) =>
        (idx >= 0 && idx < row.length) ? row[idx].trim() : '';

    for (var r = 1; r < rows.length; r++) {
      final row = rows[r];
      final lineNo = r + 1;
      final barcode = cell(row, barcodeIdx);
      final name = cell(row, nameIdx);

      if (barcode.isEmpty && name.isEmpty) continue;
      if (barcode.isEmpty) {
        errors.add('Satır $lineNo: Barkod boş.');
        continue;
      }
      if (name.isEmpty) {
        errors.add('Satır $lineNo ($barcode): Ürün adı boş.');
        continue;
      }

      var sellingKurus = 0;
      final priceRaw = cell(row, priceIdx);
      if (priceRaw.isNotEmpty) {
        final parsed = priceIsKurus
            ? int.tryParse(priceRaw)
            : Money.parseToKurus(priceRaw.replaceAll('₺', '').replaceAll('TL', ''));
        if (parsed == null || parsed < 0) {
          errors.add('Satır $lineNo ($barcode): Geçersiz satış fiyatı "$priceRaw".');
          continue;
        }
        sellingKurus = parsed;
      }

      var stock = 0;
      final stockRaw = cell(row, stockIdx);
      if (stockRaw.isNotEmpty) {
        final parsed = int.tryParse(stockRaw);
        if (parsed == null) {
          errors.add('Satır $lineNo ($barcode): Geçersiz stok "$stockRaw".');
          continue;
        }
        stock = parsed;
      }

      int? packSize;
      final packRaw = cell(row, packIdx);
      if (packRaw.isNotEmpty) {
        final parsed = int.tryParse(packRaw);
        if (parsed == null || parsed <= 0) {
          errors.add('Satır $lineNo ($barcode): Geçersiz koli içi "$packRaw".');
          continue;
        }
        packSize = parsed;
      }

      byBarcode[barcode] = Product(
        barcode: barcode,
        name: name,
        sellingPriceKurus: sellingKurus,
        currentStock: stock,
        packSize: packSize,
      );
    }

    return ProductImportPlan(
      products: byBarcode.values.toList(),
      errors: errors,
    );
  }

  Future<ProductImportPreview> previewImport(ProductImportPlan plan) async {
    final rows = await _appDb.db.query('products', columns: ['barcode']);
    final existing = rows.map((r) => r['barcode'] as String).toSet();
    var newCount = 0;
    var existingCount = 0;
    for (final p in plan.products) {
      if (existing.contains(p.barcode)) {
        existingCount++;
      } else {
        newCount++;
      }
    }
    return ProductImportPreview(
      plan: plan,
      newCount: newCount,
      existingCount: existingCount,
    );
  }

  /// Geçerli ürünleri tek SQLite transaction içinde kaydeder.
  Future<ProductImportSummary> applyImport(
    ProductImportPlan plan, {
    required ImportConflictMode conflictMode,
  }) async {
    var inserted = 0;
    var updated = 0;
    var skipped = 0;

    await _appDb.db.transaction((txn) async {
      final existingRows = await txn.query('products', columns: ['barcode']);
      final existing = existingRows.map((r) => r['barcode'] as String).toSet();

      for (final p in plan.products) {
        if (!existing.contains(p.barcode)) {
          await txn.insert('products', p.toMap(), conflictAlgorithm: ConflictAlgorithm.abort);
          existing.add(p.barcode);
          inserted++;
        } else if (conflictMode == ImportConflictMode.skipExisting) {
          skipped++;
        } else {
          // Mevcut ürünün stoğu korunur; yalnızca ad, satış fiyatı ve koli güncellenir.
          await txn.update(
            'products',
            {
              'name': p.name,
              'selling_price_kurus': p.sellingPriceKurus,
              'pack_size': p.packSize,
              'is_active': 1,
            },
            where: 'barcode = ?',
            whereArgs: [p.barcode],
          );
          updated++;
        }
      }
    });

    return ProductImportSummary(inserted: inserted, updated: updated, skipped: skipped);
  }

  /// Örnek içe aktarma CSV şablonu.
  Uint8List sampleCsvBytes() => CsvCodec.encodeBytes(const [
        ['barkod', 'urun_adi', 'satis_fiyati', 'mevcut_stok', 'koli_ici'],
        ['0012345', 'Örnek Şeker 1 kg', '45,90', '10', '12'],
        ['8690000000012', 'Örnek Süt 1L', '32,50', '24', '12'],
      ]);

  /// Tüm ürünleri CSV olarak dışa aktarır.
  Future<Uint8List> exportProductsCsvBytes() async {
    final rows = await _appDb.db.query('products', orderBy: 'name COLLATE NOCASE');
    final table = <List<String>>[
      ['barkod', 'urun_adi', 'satis_fiyati', 'mevcut_stok', 'koli_ici', 'aktif'],
      for (final m in rows)
        [
          m['barcode'] as String,
          m['name'] as String,
          Money.format(m['selling_price_kurus'] as int),
          '${m['current_stock']}',
          m['pack_size']?.toString() ?? '',
          (m['is_active'] as int) == 1 ? '1' : '0',
        ],
    ];
    return CsvCodec.encodeBytes(table);
  }

  /// Tüm veritabanını (products, receipts, stock_entries) JSON olarak dışa aktarır.
  Future<Uint8List> exportBackupJsonBytes() async {
    final products = await _appDb.db.query('products', orderBy: 'barcode');
    final receipts = await _appDb.db.query('receipts', orderBy: 'receipt_date');
    final entries = await _appDb.db.query('stock_entries', orderBy: 'rowid');
    final payload = {
      'version': 1,
      'exported_at': DateTime.now().toIso8601String(),
      'products': products,
      'receipts': receipts,
      'stock_entries': entries,
    };
    return Uint8List.fromList(utf8.encode(const JsonEncoder.withIndent('  ').convert(payload)));
  }

  /// JSON yedeğini tek transaction içinde geri yükler (mevcut tabloları değiştirir).
  Future<BackupRestoreSummary> restoreBackupJsonBytes(Uint8List bytes) async {
    final decoded = jsonDecode(utf8.decode(bytes));
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Geçersiz yedek dosyası.');
    }
    final products = (decoded['products'] as List?)?.cast<Map<String, dynamic>>();
    final receipts = (decoded['receipts'] as List?)?.cast<Map<String, dynamic>>();
    final entries = (decoded['stock_entries'] as List?)?.cast<Map<String, dynamic>>();
    if (products == null || receipts == null || entries == null) {
      throw const FormatException('Yedek dosyasında beklenen tablolar eksik.');
    }
    if (products.isEmpty && receipts.isEmpty && entries.isEmpty) {
      throw const FormatException('Boş yedek dosyası ile mevcut veritabanı silinemez.');
    }

    await _appDb.db.transaction((txn) async {
      await txn.delete('stock_entries');
      await txn.delete('receipts');
      await txn.delete('products');

      for (final p in products) {
        await txn.insert('products', Map<String, Object?>.from(p));
      }
      for (final r in receipts) {
        await txn.insert('receipts', Map<String, Object?>.from(r));
      }
      for (final e in entries) {
        await txn.insert('stock_entries', Map<String, Object?>.from(e));
      }
    });

    return BackupRestoreSummary(
      products: products.length,
      receipts: receipts.length,
      stockEntries: entries.length,
    );
  }
}
