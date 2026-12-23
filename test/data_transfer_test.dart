import 'dart:convert';
import 'dart:typed_data';

import 'package:excel/excel.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stok_takip/core/csv_codec.dart';
import 'package:stok_takip/data/app_database.dart';
import 'package:stok_takip/data/product_repository.dart';
import 'package:stok_takip/data/product_transfer_service.dart';
import 'package:stok_takip/data/receipt_repository.dart';
import 'package:stok_takip/domain/models.dart';

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late AppDatabase db;
  late ProductRepository products;
  late ReceiptRepository receipts;
  late ProductTransferService transfer;

  setUp(() async {
    db = await AppDatabase.open(path: inMemoryDatabasePath);
    products = ProductRepository(db);
    receipts = ReceiptRepository(db);
    transfer = ProductTransferService(db);
  });

  tearDown(() => db.close());

  test('Türkçe CSV (BOM + noktalı virgül) baştaki sıfırları ve kuruşu korur', () async {
    const csv = '\uFEFFbarkod;urun_adi;satis_fiyati;mevcut_stok;koli_ici\r\n'
        '0012345;Şeker 1 kg;45,90;10;12\r\n'
        '8690000000012;"Süt, Tam Yağlı";32.5;24;\r\n'
        ';Eksik Barkod;10;0;\r\n';
    final plan = transfer.parseCsvBytes(Uint8List.fromList(utf8.encode(csv)));
    expect(plan.products.length, 2);
    expect(plan.errors.length, 1);

    final first = plan.products.firstWhere((p) => p.barcode == '0012345');
    expect(first.name, 'Şeker 1 kg');
    expect(first.sellingPriceKurus, 4590);
    expect(first.currentStock, 10);
    expect(first.packSize, 12);

    final second = plan.products.firstWhere((p) => p.barcode == '8690000000012');
    expect(second.name, 'Süt, Tam Yağlı');
    expect(second.sellingPriceKurus, 3250);
  });

  test('Excel (.xlsx) içe aktarma ve çakışma modları (stok korunur)', () async {
    await products.insert(const Product(
      barcode: '0012345',
      name: 'Eski Ad',
      sellingPriceKurus: 1000,
      currentStock: 50,
    ));

    final excel = Excel.createExcel();
    final sheet = excel[excel.getDefaultSheet()!];
    sheet.appendRow([
      TextCellValue('Barkod'),
      TextCellValue('Ürün Adı'),
      TextCellValue('Satış Fiyatı'),
      TextCellValue('Koli'),
    ]);
    sheet.appendRow([
      TextCellValue('0012345'),
      TextCellValue('Yeni Ad'),
      DoubleCellValue(49.9),
      IntCellValue(6),
    ]);
    sheet.appendRow([
      IntCellValue(8690000000099),
      TextCellValue('Yeni Ürün'),
      TextCellValue('120,00'),
      TextCellValue(''),
    ]);

    final bytes = Uint8List.fromList(excel.encode()!);
    final plan = transfer.parseExcelBytes(bytes);
    expect(plan.errors, isEmpty);
    expect(plan.products.length, 2);

    final preview = await transfer.previewImport(plan);
    expect(preview.newCount, 1);
    expect(preview.existingCount, 1);

    // Atla modu
    final skipped = await transfer.applyImport(plan, conflictMode: ImportConflictMode.skipExisting);
    expect(skipped.inserted, 1);
    expect(skipped.skipped, 1);
    expect((await products.getByBarcode('0012345'))!.name, 'Eski Ad');

    // Güncelle modu (stok 50 korunmalı!)
    final updated = await transfer.applyImport(plan, conflictMode: ImportConflictMode.updateExisting);
    expect(updated.updated, 2);
    final p = (await products.getByBarcode('0012345'))!;
    expect(p.name, 'Yeni Ad');
    expect(p.sellingPriceKurus, 4990);
    expect(p.packSize, 6);
    expect(p.currentStock, 50);
  });

  test('CSV dışa aktarma ve tam JSON yedekleme/geri yükleme', () async {
    await products.insert(const Product(barcode: '0001', name: 'Süt', sellingPriceKurus: 3000));
    await receipts.confirmReceipt(
      Receipt(
        id: 'r-1',
        supplierName: 'Tedarikçi',
        receiptNo: 'F-1',
        receiptDate: DateTime(2026, 5, 1),
        totalAmountKurus: 24000,
      ),
      [
        const StockEntry(
          id: 'e-1',
          receiptId: 'r-1',
          barcode: '0001',
          quantity: 12,
          unitPurchasePriceKurus: 2000,
        ),
      ],
    );

    final csvBytes = await transfer.exportProductsCsvBytes();
    final decodedCsv = CsvCodec.decode(utf8.decode(csvBytes));
    expect(decodedCsv.length, 2);
    expect(decodedCsv[1][0], '0001');
    expect(decodedCsv[1][2], '30,00');

    final backupBytes = await transfer.exportBackupJsonBytes();

    // Veritabanını sıfırla ve yedekten geri yükle
    await db.db.delete('stock_entries');
    await db.db.delete('receipts');
    await db.db.delete('products');

    final summary = await transfer.restoreBackupJsonBytes(backupBytes);
    expect(summary.products, 1);
    expect(summary.receipts, 1);
    expect(summary.stockEntries, 1);

    final restoredProduct = (await products.getByBarcode('0001'))!;
    expect(restoredProduct.currentStock, 12);
    expect((await receipts.listReceipts()).length, 1);
  });
}
