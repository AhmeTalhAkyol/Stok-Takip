import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stok_takip/data/app_database.dart';
import 'package:stok_takip/data/product_repository.dart';
import 'package:stok_takip/data/receipt_repository.dart';
import 'package:stok_takip/data/sale_repository.dart';
import 'package:stok_takip/domain/models.dart';
import 'package:stok_takip/features/receipt/receipt_history_screen.dart';

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late AppDatabase db;
  late ProductRepository products;
  late ReceiptRepository receipts;

  setUp(() async {
    db = await AppDatabase.open(path: inMemoryDatabasePath);
    products = ProductRepository(db);
    receipts = ReceiptRepository(db);
    await products.insert(const Product(barcode: '0001', name: 'Süt 1L'));
    await products.insert(const Product(barcode: '0002', name: 'Şeker 1 kg'));

    await receipts.confirmReceipt(
      Receipt(
        id: 'r-old',
        supplierName: 'Şahin Gıda',
        receiptNo: 'IRS-10',
        receiptDate: DateTime(2026, 1, 10),
        totalAmountKurus: 30000,
      ),
      [
        const StockEntry(
          id: 'e-1',
          receiptId: 'r-old',
          barcode: '0001',
          quantity: 10,
          unitPurchasePriceKurus: 3000,
        ),
      ],
    );

    await receipts.confirmReceipt(
      Receipt(
        id: 'r-new',
        supplierName: 'Anadolu Toptan',
        receiptNo: 'F-99',
        receiptDate: DateTime(2026, 2, 15),
        totalAmountKurus: 55000, // satırlar toplamı 54000 -> +10,00 TL fark
      ),
      [
        const StockEntry(
          id: 'e-2',
          receiptId: 'r-new',
          barcode: '0001',
          quantity: 12,
          unitPurchasePriceKurus: 2500,
        ),
        const StockEntry(
          id: 'e-3',
          receiptId: 'r-new',
          barcode: '0002',
          quantity: 6,
          unitPurchasePriceKurus: 4000,
        ),
      ],
    );
  });

  tearDown(() => db.close());

  test('fiş geçmişi tarihe göre sıralanır, özet ve Türkçe arama çalışır', () async {
    final all = await receipts.listReceipts();
    expect(all.length, 2);
    expect(all.first.receipt.id, 'r-new');
    expect(all.first.lineCount, 2);
    expect(all.first.totalQuantity, 18);
    expect(all.first.computedTotalKurus, 54000);
    expect(all.first.differenceKurus, 1000);

    final byTurkish = await receipts.listReceipts(query: 'sahin');
    expect(byTurkish.map((e) => e.receipt.id), ['r-old']);

    final byNo = await receipts.listReceipts(query: 'f-99');
    expect(byNo.map((e) => e.receipt.id), ['r-new']);

    final janOnly = await receipts.listReceipts(year: 2026, month: 1);
    expect(janOnly.map((e) => e.receipt.id), ['r-old']);

    final febOnly = await receipts.listReceipts(year: 2026, month: 2);
    expect(febOnly.map((e) => e.receipt.id), ['r-new']);
  });

  test('fiş satırları ürün adıyla birlikte gelir', () async {
    final entries = await receipts.getEntries('r-new');
    expect(entries.length, 2);
    expect(entries[0].productName, 'Süt 1L');
    expect(entries[0].entry.lineTotalKurus, 30000);
    expect(entries[1].productName, 'Şeker 1 kg');
    expect(entries[1].entry.lineTotalKurus, 24000);
  });

  testWidgets('fiş geçmişi ay filtresi (Tümü / ay seçimi) ve detay ekranı açılır', (tester) async {
    await tester.pumpWidget(
      Provider<ReceiptRepository>.value(
        value: receipts,
        child: const MaterialApp(home: ReceiptHistoryScreen()),
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();

    // Varsayılan mevcut ay seçilidir; ay çiplerinde Şubat 2026 ve Ocak 2026 görünür.
    expect(find.text('Şubat 2026'), findsOneWidget);
    expect(find.text('Ocak 2026'), findsOneWidget);

    // "Tümü" ay çipine dokununca tüm ayların kayıtları listelenir.
    await tester.tap(find.widgetWithText(ChoiceChip, 'Tümü'));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();

    expect(find.text('Anadolu Toptan'), findsOneWidget);
    expect(find.text('Şahin Gıda'), findsOneWidget);
    expect(find.text('Fark: +10,00 ₺'), findsOneWidget);

    await tester.tap(find.text('Anadolu Toptan'));
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();

    expect(find.text('Süt 1L'), findsOneWidget);
    expect(find.text('Şeker 1 kg'), findsOneWidget);
    expect(find.text('540,00 ₺'), findsOneWidget);
    expect(find.text('550,00 ₺'), findsOneWidget);
  });

  test('adetli ve kiloluk karışık fişte miktar özeti ayrı formatlanır', () async {
    await products.insert(const Product(
      barcode: '2701402',
      name: 'Biber Salçası',
      isWeighted: true,
    ));
    await receipts.confirmReceipt(
      Receipt(
        id: 'r-mixed',
        supplierName: 'Karma Tedarik',
        receiptDate: DateTime(2026, 3, 1),
        totalAmountKurus: 25000,
      ),
      [
        const StockEntry(
          id: 'e-mix-1',
          receiptId: 'r-mixed',
          barcode: '0001',
          quantity: 2,
          unitPurchasePriceKurus: 5000,
        ),
        const StockEntry(
          id: 'e-mix-2',
          receiptId: 'r-mixed',
          barcode: '2701402',
          quantity: 1500, // 1,500 kg
          unitPurchasePriceKurus: 10000,
        ),
      ],
    );

    final summary = (await receipts.getSummaryById('r-mixed'))!;
    expect(summary.totalQuantity, 2);
    expect(summary.totalWeightGrams, 1500);
    expect(summary.formattedQuantitySummary, '2 adet + 1,500 kg');
  });

  test('updateEntry en son fişin fiyatını düzenleyince ürün alış fiyatını günceller, eski fişte dokunmaz',
      () async {
    // r-old (10 Ocak): 30,00 TL, r-new (15 Şubat): 25,00 TL -> güncel alış 25,00 TL KDV dahil (%1 net = 2475)
    expect((await products.getByBarcode('0001'))!.purchasePriceKurus, 2475);

    // Eski fiş (r-old) düzenlenince güncel ürün alış fiyatı değişmemeli
    await receipts.updateEntry(const StockEntry(
      id: 'e-1',
      receiptId: 'r-old',
      barcode: '0001',
      quantity: 10,
      unitPurchasePriceKurus: 4000,
    ));
    expect((await products.getByBarcode('0001'))!.purchasePriceKurus, 2475);

    // En son fiş (r-new) düzenlenince güncel ürün alış fiyatı güncellenmeli (30,30 TL -> %1 net = 3000)
    await receipts.updateEntry(const StockEntry(
      id: 'e-2',
      receiptId: 'r-new',
      barcode: '0001',
      quantity: 12,
      unitPurchasePriceKurus: 3030,
    ));
    expect((await products.getByBarcode('0001'))!.purchasePriceKurus, 3000);
  });

  testWidgets('yerel fotoğraf dosyası silinmiş ve bulut URL yoksa detay ekranı çökmez ve fotoğraf kaldırılabilir',
      (tester) async {
    late ReceiptSummary summary;
    await tester.runAsync(() async {
      await receipts.updateReceiptPhoto('r-new', '/olmayan/dosya/foto.jpg');
      summary = (await receipts.getSummaryById('r-new'))!;
    });
    expect(summary.receipt.hasPhoto, true);
    expect(summary.receipt.photoUrl, isNull);

    await tester.pumpWidget(
      Provider<ReceiptRepository>.value(
        value: receipts,
        child: MaterialApp(home: ReceiptDetailScreen(summary: summary)),
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();

    // Çökmeden açılmalı
    expect(find.text('Süt 1L'), findsOneWidget);

    // Fotoğraf seçeneklerinden kaldırma akışı çalışmalı
    await tester.tap(find.byTooltip('Fotoğraf seçenekleri'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Fotoğrafı kaldır'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Kaldır'));
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pumpAndSettle();

    late ReceiptSummary after;
    await tester.runAsync(() async {
      after = (await receipts.getSummaryById('r-new'))!;
    });
    expect(after.receipt.hasPhoto, false);
  });

  test('updateReceiptHeader Fiş -> Fatura geçişinde satır KDV oranlarını ürün kartından doldurur',
      () async {
    await products.insert(const Product(barcode: '0020', name: 'Şampuan', vatRate: 20));
    await receipts.confirmReceipt(
      Receipt(
        id: 'r-fis',
        supplierName: 'Kozmetik AŞ',
        receiptDate: DateTime(2026, 4, 1),
        totalAmountKurus: 12000,
        docType: ReceiptType.receipt,
      ),
      const [
        StockEntry(
          id: 'e-fis-1',
          receiptId: 'r-fis',
          barcode: '0020',
          quantity: 1,
          unitPurchasePriceKurus: 12000,
          vatRate: 0,
        ),
      ],
    );

    // Fiş -> Fatura geçişi: satır KDV oranı ürün kartından (%20) dolmalı
    await receipts.updateReceiptHeader(Receipt(
      id: 'r-fis',
      supplierName: 'Kozmetik AŞ',
      receiptDate: DateTime(2026, 4, 1),
      totalAmountKurus: 12000,
      docType: ReceiptType.invoice,
    ));

    final entries = await receipts.getEntries('r-fis');
    expect(entries.single.entry.vatRate, 20);
    final summary = (await receipts.getSummaryById('r-fis'))!;
    expect(summary.totalVatKurus, 2000);

    // Fatura satırını bilinçli olarak %0 yaptıktan sonra başlık düzenlenirse %0 korunmalı
    await receipts.updateEntry(const StockEntry(
      id: 'e-fis-1',
      receiptId: 'r-fis',
      barcode: '0020',
      quantity: 1,
      unitPurchasePriceKurus: 12000,
      vatRate: 0,
    ));
    await receipts.updateReceiptHeader(Receipt(
      id: 'r-fis',
      supplierName: 'Kozmetik AŞ Güncel',
      receiptDate: DateTime(2026, 4, 1),
      totalAmountKurus: 12000,
      docType: ReceiptType.invoice,
    ));
    final entriesAfterHeaderEdit = await receipts.getEntries('r-fis');
    expect(entriesAfterHeaderEdit.single.entry.vatRate, 0);
  });

  test('son fiş silinince alış fiyatı önceki aktif fişe döner ve updateEntry silinen fişi yoksayar',
      () async {
    await products.insert(const Product(barcode: '0030', name: 'Kahve', vatRate: 0));

    // 1. fiş: 100 TL
    await receipts.confirmReceipt(
      Receipt(
        id: 'r-del-1',
        supplierName: 'Tedarikçi 1',
        receiptDate: DateTime(2026, 4, 1),
        totalAmountKurus: 10000,
      ),
      const [
        StockEntry(
          id: 'e-del-1',
          receiptId: 'r-del-1',
          barcode: '0030',
          quantity: 5,
          unitPurchasePriceKurus: 10000,
          vatRate: 0,
        ),
      ],
    );
    // 2. fiş (daha yeni): 150 TL
    await receipts.confirmReceipt(
      Receipt(
        id: 'r-del-2',
        supplierName: 'Tedarikçi 2',
        receiptDate: DateTime(2026, 4, 10),
        totalAmountKurus: 15000,
      ),
      const [
        StockEntry(
          id: 'e-del-2',
          receiptId: 'r-del-2',
          barcode: '0030',
          quantity: 5,
          unitPurchasePriceKurus: 15000,
          vatRate: 0,
        ),
      ],
    );
    expect((await products.getByBarcode('0030'))!.purchasePriceKurus, 15000);

    // 2. fiş silinince ürün alış fiyatı 1. fişin fiyatına (100 TL) geri dönmeli
    await receipts.deleteReceipt('r-del-2');
    expect((await products.getByBarcode('0030'))!.purchasePriceKurus, 10000);
    expect((await products.getByBarcode('0030'))!.currentStock, 5);

    // Şimdi 1. fişin satır fiyatı 110 TL'ye düzeltilince (silinmiş r-del-2 yoksayılarak) ürün kartı güncellenmeli
    await receipts.updateEntry(const StockEntry(
      id: 'e-del-1',
      receiptId: 'r-del-1',
      barcode: '0030',
      quantity: 5,
      unitPurchasePriceKurus: 11000,
      vatRate: 0,
    ));
    expect((await products.getByBarcode('0030'))!.purchasePriceKurus, 11000);
  });

  test('ürün kartında elle güncellenen alış fiyatı eski fiş fiyatına göre satış kârında önceliklidir',
      () async {
    final sales = SaleRepository(db);
    await products.insert(const Product(
      barcode: '0040',
      name: 'Bal',
      sellingPriceKurus: 20000,
      vatRate: 0,
    ));
    await receipts.confirmReceipt(
      Receipt(
        id: 'r-bal',
        supplierName: 'Arıcı',
        receiptDate: DateTime(2026, 4, 1),
        totalAmountKurus: 10000,
      ),
      const [
        StockEntry(
          id: 'e-bal',
          receiptId: 'r-bal',
          barcode: '0040',
          quantity: 10,
          unitPurchasePriceKurus: 10000,
          vatRate: 0,
        ),
      ],
    );
    // Kullanıcı ürün kartından alış fiyatını 140 TL'ye güncelliyor
    await products.update(const Product(
      barcode: '0040',
      name: 'Bal',
      sellingPriceKurus: 20000,
      purchasePriceKurus: 14000,
      vatRate: 0,
    ));
    final saleTime = DateTime(2026, 4, 2, 12, 0);
    await sales.recordSale(
      Sale(
        id: 's-bal',
        saleDate: saleTime,
        paymentMethod: PaymentMethod.cash,
        subtotalKurus: 20000,
        finalTotalKurus: 20000,
        priceAdjustmentKurus: 0,
      ),
      const [
        SaleItem(
          id: 'si-bal',
          saleId: 's-bal',
          barcode: '0040',
          quantity: 1,
          isWeighted: false,
          unitPriceKurus: 20000,
          lineTotalKurus: 20000,
          vatRate: 0,
          vatKurus: 0,
        ),
      ],
    );

    final report = await sales.getReport(
      from: DateTime(2026, 4, 2, 0, 0),
      to: DateTime(2026, 4, 3, 0, 0),
    );
    expect(report.totalCostKurus, 14000);
    expect(report.estimatedProfitKurus, 6000);
  });
}
