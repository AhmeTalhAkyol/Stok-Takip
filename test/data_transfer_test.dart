import 'dart:convert';
import 'dart:typed_data';

import 'package:excel/excel.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stok_takip/core/csv_codec.dart';
import 'package:stok_takip/data/app_database.dart';
import 'package:stok_takip/data/expense_repository.dart';
import 'package:stok_takip/data/product_repository.dart';
import 'package:stok_takip/data/product_transfer_service.dart';
import 'package:stok_takip/data/receipt_repository.dart';
import 'package:stok_takip/data/sale_repository.dart';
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

  test('tam JSON yedekleme/geri yükleme satışları da korur ve FK hatası vermez', () async {
    final salesRepo = SaleRepository(db);
    await products.insert(const Product(barcode: '0001', name: 'Süt', sellingPriceKurus: 3000, currentStock: 10));
    await salesRepo.recordSale(
      Sale(
        id: 's-1',
        saleDate: DateTime(2026, 12, 24, 10, 0),
        paymentMethod: PaymentMethod.cash,
        subtotalKurus: 6000,
        finalTotalKurus: 6000,
        priceAdjustmentKurus: 0,
      ),
      const [
        SaleItem(
          id: 'si-1',
          saleId: 's-1',
          barcode: '0001',
          quantity: 2,
          isWeighted: false,
          unitPriceKurus: 3000,
          lineTotalKurus: 6000,
        ),
      ],
    );

    final backupBytes = await transfer.exportBackupJsonBytes();

    // Mevcut satış varken doğrudan geri yükleme FK hatası vermeden çalışmalı.
    final summary = await transfer.restoreBackupJsonBytes(backupBytes);
    expect(summary.products, 1);
    expect(summary.sales, 1);
    expect(summary.saleItems, 1);

    final report = await salesRepo.getReport(
      from: DateTime(2026, 12, 24),
      to: DateTime(2026, 12, 25),
    );
    expect(report.saleCount, 1);
    expect(report.finalTotalKurus, 6000);
    expect((await products.getByBarcode('0001'))!.currentStock, 8);
  });

  test('CSV içe/dışa aktarma KDV oranını (%0/%1/%20) ve kiloluk bayrağını korur', () async {
    const csv = '\uFEFFbarkod;urun_adi;satis_fiyati;kdv_orani;kiloluk\r\n'
        '001;Şampuan;120,00;%20;0\r\n'
        '002;Biber Salçası;150,00;1;evet\r\n'
        '003;İstisna Ürün;50,00;0;hayır\r\n'
        '004;Hatalı KDV;10,00;18;0\r\n';
    final plan = transfer.parseCsvBytes(Uint8List.fromList(utf8.encode(csv)));
    expect(plan.hasVatColumn, true);
    expect(plan.hasWeightedColumn, true);
    expect(plan.products.length, 3);
    expect(plan.errors.length, 1);

    await transfer.applyImport(plan, conflictMode: ImportConflictMode.skipExisting);
    expect((await products.getByBarcode('001'))!.vatRate, 20);
    expect((await products.getByBarcode('002'))!.isWeighted, true);
    expect((await products.getByBarcode('003'))!.vatRate, 0);

    // KDV sütunu olmayan CSV ile güncelleme yapılırsa mevcut KDV oranı (20) korunmalı.
    const updateNoVat = 'barkod;urun_adi;satis_fiyati\r\n001;Şampuan Yeni;130,00\r\n';
    final planNoVat = transfer.parseCsvBytes(Uint8List.fromList(utf8.encode(updateNoVat)));
    expect(planNoVat.hasVatColumn, false);
    await transfer.applyImport(planNoVat, conflictMode: ImportConflictMode.updateExisting);
    final updated = (await products.getByBarcode('001'))!;
    expect(updated.name, 'Şampuan Yeni');
    expect(updated.vatRate, 20);

    // Dışa aktarılan CSV'de kdv_orani ve kiloluk sütunları yer almalı.
    final exported = CsvCodec.decode(utf8.decode(await transfer.exportProductsCsvBytes()));
    expect(exported.first, containsAll(['kdv_orani', 'kiloluk']));
  });

  test('marka Excel (çok satırlı başlık, tekrar eden ara başlıklar, %10 KDV, çoklu sayfa) otomatik okunur',
      () async {
    final excel = Excel.createExcel();
    final defaultSheet = excel.getDefaultSheet()!;

    // Sayfa 1: Workbook 1 benzeri (#VALUE!, 2. satır başlık, ara başlık tekrarı, %10/%20 KDV)
    final s1 = excel[defaultSheet];
    s1.appendRow([TextCellValue('#VALUE!')]);
    s1.appendRow([
      TextCellValue(''),
      TextCellValue('S.NO'),
      TextCellValue('ÜRÜN BARKODU'),
      TextCellValue('ÜRÜN'),
      TextCellValue('GR - ML'),
      TextCellValue('KOLİ\nİÇİ'),
      TextCellValue('FİYATI'),
      TextCellValue('PERAKENDE FİYATI'),
      TextCellValue('KDV'),
    ]);
    s1.appendRow([
      TextCellValue('BİTKİSEL KOZMETİK'),
      IntCellValue(1),
      TextCellValue('8680250144802'),
      TextCellValue('H.P ALOEVERA JEL'),
      TextCellValue('200 ML'),
      IntCellValue(12),
      DoubleCellValue(85.0),
      DoubleCellValue(170.0),
      DoubleCellValue(0.20),
    ]);
    // Tekrar eden ara başlık
    s1.appendRow([
      TextCellValue(''),
      TextCellValue('S.NO'),
      TextCellValue('ÜRÜN BARKODU'),
      TextCellValue('ÜRÜN'),
      TextCellValue('GR - ML'),
      TextCellValue('KOLİ\nİÇİ'),
      TextCellValue('FİYATI'),
      TextCellValue('PERAKENDE FİYATI'),
      TextCellValue('KDV'),
    ]);
    s1.appendRow([
      TextCellValue('BİTKİSEL YAĞLAR'),
      IntCellValue(2),
      TextCellValue('8680250142600'),
      TextCellValue('H.P ALABALIK YAĞI'),
      TextCellValue('50 ML'),
      IntCellValue(12),
      DoubleCellValue(70.0),
      DoubleCellValue(140.0),
      DoubleCellValue(0.10),
    ]);

    // Sayfa 2: Workbook 2 benzeri (3 satırlı başlık + formül sütunu)
    final s2 = excel['Bitkisel Kozmetik'];
    s2.appendRow([TextCellValue('FİYAT LİSTESİ')]);
    s2.appendRow([
      TextCellValue(''),
      TextCellValue(''),
      TextCellValue(''),
      TextCellValue(''),
      TextCellValue('Koli'),
      TextCellValue(''),
      TextCellValue('Önerilen'),
      TextCellValue('KDV dahil'),
      TextCellValue('KDV hariç'),
    ]);
    s2.appendRow([
      TextCellValue('Marka'),
      TextCellValue('Barkodu'),
      TextCellValue('Ürün'),
      TextCellValue('Miktar'),
      TextCellValue('içi'),
      TextCellValue('KDV'),
      TextCellValue('Perakende'),
      TextCellValue('Toptan'),
      TextCellValue('Toptan'),
    ]);
    s2.appendRow([
      TextCellValue(''),
      TextCellValue(''),
      TextCellValue(''),
      TextCellValue('(ml/gr)'),
      TextCellValue('Adet'),
      TextCellValue(''),
      TextCellValue('Fiyatı'),
      TextCellValue('Fiyatı'),
      TextCellValue('Fiyatı'),
    ]);
    s2.appendRow([
      TextCellValue('DESTEK'),
      TextCellValue('8699649126572'),
      TextCellValue('KOLLAGEN KREM'),
      IntCellValue(50),
      IntCellValue(3),
      IntCellValue(20),
      DoubleCellValue(495.0),
      DoubleCellValue(240.0),
      const FormulaCellValue('=+H5/1.2'),
    ]);

    // Sayfa 3: Barkodsuz şartlar sayfası -> otomatik atlanmalı
    final s3 = excel['Şartlar'];
    s3.appendRow([TextCellValue('ÇALIŞMA ŞARTLARI')]);
    s3.appendRow([TextCellValue('İade alınmaz.')]);

    final bytes = Uint8List.fromList(excel.encode()!);
    final inspection = transfer.inspectExcelBytes(bytes);
    expect(inspection.sheets.length, 2);
    expect(inspection.skippedSheets, ['Şartlar']);

    final plan = transfer.buildPlanFromInspection(inspection);
    expect(plan.errors, isEmpty);
    expect(plan.products.length, 3);

    final aloe = plan.products.firstWhere((p) => p.barcode == '8680250144802');
    expect(aloe.name, 'H.P ALOEVERA JEL 200 ML');
    expect(aloe.vatRate, 20);
    expect(aloe.packSize, 12);
    expect(aloe.purchasePriceKurus, 8500);
    expect(aloe.sellingPriceKurus, 14167); // 170 TL KDV dahil -> 141,67 TL KDV hariç

    final alabalik = plan.products.firstWhere((p) => p.barcode == '8680250142600');
    expect(alabalik.vatRate, 10);

    final kollagen = plan.products.firstWhere((p) => p.barcode == '8699649126572');
    expect(kollagen.name, 'DESTEK KOLLAGEN KREM 50 ml');
    expect(kollagen.purchasePriceKurus, 20000); // 240 TL KDV dahil -> 200 TL KDV hariç
    expect(kollagen.vatRate, 20);
  });

  test('updateExisting modunda dosyada olmayan satis fiyati ve koli bilgisi sifirlanmaz', () async {
    await products.insert(const Product(
      barcode: '001',
      name: 'Eski Ad',
      sellingPriceKurus: 15000,
      purchasePriceKurus: 8000,
      packSize: 12,
      vatRate: 20,
    ));

    // Sadece barkod, ad ve alis fiyati iceren liste (satis fiyati ve koli sutunu yok)
    const csv = 'barkod;urun_adi;alis_fiyati\r\n001;Yeni Ad;90,00\r\n';
    final plan = transfer.parseCsvBytes(Uint8List.fromList(utf8.encode(csv)));
    expect(plan.hasSellingPriceColumn, false);
    expect(plan.hasPackSizeColumn, false);
    expect(plan.hasPurchasePriceColumn, true);

    await transfer.applyImport(plan, conflictMode: ImportConflictMode.updateExisting);
    final updated = (await products.getByBarcode('001'))!;
    expect(updated.name, 'Yeni Ad');
    expect(updated.purchasePriceKurus, 9000);
    expect(updated.sellingPriceKurus, 15000); // sifirlanmamali
    expect(updated.packSize, 12); // null olmamali
    expect(updated.vatRate, 20);
  });

  test('tam JSON yedekleme/geri yukleme gider (expenses) kayitlarini da korur', () async {
    final expenseRepo = ExpenseRepository(db);
    await expenseRepo.insert(Expense(
      id: 'exp-1',
      expenseDate: DateTime(2026, 12, 20),
      category: 'Kira',
      amountKurus: 2500000,
      paymentMethod: PaymentMethod.card,
      note: 'Aralık kirası',
    ));

    final backupBytes = await transfer.exportBackupJsonBytes();

    // Mevcut gideri değiştirip ekstra gider ekle, sonra yedekten dön
    await expenseRepo.insert(Expense(
      id: 'exp-extra',
      expenseDate: DateTime(2026, 12, 21),
      category: 'Elektrik',
      amountKurus: 300000,
    ));
    final summary = await transfer.restoreBackupJsonBytes(backupBytes);
    expect(summary.expenses, 1);

    final restored = await expenseRepo.listExpenses();
    expect(restored.length, 1);
    expect(restored.first.id, 'exp-1');
    expect(restored.first.category, 'Kira');
    expect(restored.first.amountKurus, 2500000);
    expect(restored.first.note, 'Aralık kirası');

    // Geri yüklenen kayıtlar sonraki bulut senkronunda ezilmemek için is_dirty = 1 olmalı
    final expRows = await db.db.query('expenses', columns: ['is_dirty']);
    expect(expRows.single['is_dirty'], 1);
  });
}
