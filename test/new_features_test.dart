import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stok_takip/data/app_database.dart';
import 'package:stok_takip/data/product_repository.dart';
import 'package:stok_takip/data/receipt_repository.dart';
import 'package:stok_takip/data/sale_repository.dart';
import 'package:stok_takip/domain/models.dart';
import 'package:stok_takip/features/receipt/receipt_draft.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late AppDatabase appDb;
  late ProductRepository products;
  late ReceiptRepository receipts;

  setUp(() async {
    appDb = await AppDatabase.open(path: inMemoryDatabasePath);
    products = ProductRepository(appDb);
    receipts = ReceiptRepository(appDb);
  });

  tearDown(() async {
    await appDb.close();
  });

  test('SKT takibi: expiryDate kaydedilir, getEntries ve listExpiringBatches dogru calisir',
      () async {
    await products.insert(const Product(
      barcode: '8691000000001',
      name: 'DESTEK KREM 50ML',
      sellingPriceKurus: 10000,
    ));
    await products.insert(const Product(
      barcode: '8691000000002',
      name: 'H.P YAG 20ML',
      sellingPriceKurus: 15000,
    ));

    final now = DateTime.now();
    final soonDate = DateTime(now.year, now.month, now.day).add(const Duration(days: 15));
    final farDate = DateTime(now.year, now.month, now.day).add(const Duration(days: 120));

    final receipt = Receipt(
      id: 'rcpt-skt-1',
      supplierName: 'Destek Kozmetik',
      receiptDate: now,
      totalAmountKurus: 50000,
      docType: ReceiptType.invoice,
    );
    await receipts.confirmReceipt(receipt, [
      StockEntry(
        id: 'ent-1',
        receiptId: receipt.id,
        barcode: '8691000000001',
        quantity: 5,
        unitPurchasePriceKurus: 5000,
        vatRate: 20,
        expiryDate: soonDate,
      ),
      StockEntry(
        id: 'ent-2',
        receiptId: receipt.id,
        barcode: '8691000000002',
        quantity: 3,
        unitPurchasePriceKurus: 8000,
        vatRate: 20,
        expiryDate: farDate,
      ),
      StockEntry(
        id: 'ent-3',
        receiptId: receipt.id,
        barcode: '8691000000002',
        quantity: 2,
        unitPurchasePriceKurus: 8000,
        vatRate: 20,
      ),
    ]);

    final entries = await receipts.getEntries(receipt.id);
    expect(entries.length, 3);
    expect(StockEntry.formatDateOnly(entries[0].entry.expiryDate),
        StockEntry.formatDateOnly(soonDate));
    expect(entries[2].entry.expiryDate, isNull);

    final allExpiring = await receipts.listExpiringBatches();
    expect(allExpiring.length, 2);
    expect(allExpiring.first.barcode, '8691000000001');
    expect(allExpiring.last.barcode, '8691000000002');

    final within30 = await receipts.listExpiringBatches(maxDaysFromNow: 30);
    expect(within30.length, 1);
    expect(within30.first.barcode, '8691000000001');
  });

  test('ReceiptDraft expiryDate JSON donusumu ve guncelleme', () {
    final exp = DateTime(2027, 6, 15);
    final draft = ReceiptDraft(supplierName: 'Test', receiptDate: DateTime(2026, 12, 25));
    draft.putLine(DraftLine(
      barcode: '123456',
      productName: 'Test Urun',
      quantity: 2,
      unitPriceKurus: 1000,
      expiryDate: exp,
    ));
    final restored = ReceiptDraft.fromJson(draft.toJson());
    expect(StockEntry.formatDateOnly(restored.lines.first.expiryDate), '2027-06-15');

    final newExp = DateTime(2028, 1, 1);
    restored.addToLine('123456', 3, 1200, expiryDate: newExp);
    expect(restored.lines.first.quantity, 5);
    expect(StockEntry.formatDateOnly(restored.lines.first.expiryDate), '2028-01-01');
  });

  test('Toplu fiyat guncelleme: filtre, % zam/indirim ve yuvarlama', () async {
    // %1 KDV ile: net 9901 -> gross ~10000 (100 TL)
    await products.insert(const Product(
      barcode: '8692000000001',
      name: 'DESTEK CAYI 100GR',
      sellingPriceKurus: 9901,
      vatRate: 1,
    ));
    await products.insert(const Product(
      barcode: '8692000000002',
      name: 'DESTEK UCRETSIZ',
      sellingPriceKurus: 0,
      vatRate: 1,
    ));
    await products.insert(const Product(
      barcode: '8692000000003',
      name: 'H.P KREM 50ML',
      sellingPriceKurus: 20000,
      vatRate: 1,
    ));

    // Sadece DESTEK urunlerine +%10 ve 1 TL (100 kurus) yuvarlama
    final updated = await products.bulkUpdateSellingPrice(
      query: 'destek',
      percentChange: 10,
      roundToKurus: 100,
    );
    expect(updated, 1);

    final p1 = (await products.getByBarcode('8692000000001'))!;
    final p2 = (await products.getByBarcode('8692000000002'))!;
    final p3 = (await products.getByBarcode('8692000000003'))!;

    expect(p1.sellingPriceWithVatKurus, 11000); // 100 TL -> 110 TL
    expect(p2.sellingPriceKurus, 0); // 0 fiyatli atlandi
    expect(p3.sellingPriceKurus, 20000); // filtre disi degismedi

    // Tum urunlere -%10 indirim
    final discounted = await products.bulkUpdateSellingPrice(
      query: '',
      percentChange: -10,
      roundToKurus: 100,
    );
    expect(discounted, 2);
    final p1After = (await products.getByBarcode('8692000000001'))!;
    expect(p1After.sellingPriceWithVatKurus, 9900); // 110 TL - %10 = 99 TL
  });

  test('Tedarikci ozeti: buyuk/kucuk harf birlestirme, siralama ve ay filtresi', () async {
    await products.insert(const Product(
      barcode: '8693000000001',
      name: 'Ornek Urun',
      sellingPriceKurus: 5000,
    ));

    await receipts.confirmReceipt(
      Receipt(
        id: 'r-sup-1',
        supplierName: 'Destek Kozmetik',
        receiptDate: DateTime(2026, 11, 10),
        totalAmountKurus: 100000,
        docType: ReceiptType.invoice,
      ),
      [
        const StockEntry(
          id: 'e-sup-1',
          receiptId: 'r-sup-1',
          barcode: '8693000000001',
          quantity: 10,
          unitPurchasePriceKurus: 10000,
        ),
      ],
    );
    await receipts.confirmReceipt(
      Receipt(
        id: 'r-sup-2',
        supplierName: 'DESTEK KOZMETİK',
        receiptDate: DateTime(2026, 12, 5),
        totalAmountKurus: 50000,
        docType: ReceiptType.receipt,
      ),
      [
        const StockEntry(
          id: 'e-sup-2',
          receiptId: 'r-sup-2',
          barcode: '8693000000001',
          quantity: 5,
          unitPurchasePriceKurus: 10000,
        ),
      ],
    );
    await receipts.confirmReceipt(
      Receipt(
        id: 'r-sup-3',
        supplierName: 'Herbal Palace',
        receiptDate: DateTime(2026, 12, 12),
        totalAmountKurus: 200000,
        docType: ReceiptType.invoice,
      ),
      [
        const StockEntry(
          id: 'e-sup-3',
          receiptId: 'r-sup-3',
          barcode: '8693000000001',
          quantity: 20,
          unitPurchasePriceKurus: 10000,
        ),
      ],
    );

    final all = await receipts.listSupplierSummaries();
    expect(all.length, 2);
    expect(all.first.supplierName, 'Herbal Palace');
    expect(all.first.totalAmountKurus, 200000);
    expect(all.first.invoiceCount, 1);
    expect(all.first.receiptCount, 0);

    expect(all.last.totalAmountKurus, 150000);
    expect(all.last.invoiceCount, 1);
    expect(all.last.receiptCount, 1);
    expect(all.last.totalDocumentCount, 2);

    final decOnly = await receipts.listSupplierSummaries(year: 2026, month: 12);
    expect(decOnly.length, 2);
    expect(decOnly.last.totalAmountKurus, 50000);
  });

  test('Kismi satis iadesi + kalanin iptali: stok cift eklenmez, rapor dogru hesaplanir',
      () async {
    final sales = SaleRepository(appDb);
    await products.insert(const Product(
      barcode: '8694000000001',
      name: 'Defter',
      sellingPriceKurus: 10000, // KDV haric
      currentStock: 10,
      vatRate: 20,
    ));
    await products.insert(const Product(
      barcode: '8694000000002',
      name: 'Kalem',
      sellingPriceKurus: 5000,
      currentStock: 5,
      vatRate: 20,
    ));

    final saleDate = DateTime(2026, 12, 25, 14, 0);
    await sales.recordSale(
      Sale(
        id: 'sale-partial-1',
        saleDate: saleDate,
        paymentMethod: PaymentMethod.cash,
        subtotalKurus: 42000, // 3*12000 + 1*6000 (KDV dahil %20)
        finalTotalKurus: 42000,
        priceAdjustmentKurus: 0,
      ),
      const [
        SaleItem(
          id: 'si-1',
          saleId: 'sale-partial-1',
          barcode: '8694000000001',
          quantity: 3,
          isWeighted: false,
          unitPriceKurus: 10000,
          lineTotalKurus: 36000, // 3 * 120 TL KDV dahil
          vatRate: 20,
          vatKurus: 6000,
        ),
        SaleItem(
          id: 'si-2',
          saleId: 'sale-partial-1',
          barcode: '8694000000002',
          quantity: 1,
          isWeighted: false,
          unitPriceKurus: 5000,
          lineTotalKurus: 6000, // 1 * 60 TL KDV dahil
          vatRate: 20,
          vatKurus: 1000,
        ),
      ],
    );

    // Satis sonrasi stok: Defter 7, Kalem 4
    expect((await products.getByBarcode('8694000000001'))!.currentStock, 7);
    expect((await products.getByBarcode('8694000000002'))!.currentStock, 4);

    // 1 adet Defter iade edelim (120 TL KDV dahil)
    final partial = await sales.returnSaleItems('sale-partial-1', {'si-1': 1});
    expect(partial.fullyCancelled, isFalse);
    expect(partial.returnedAmountKurus, 12000);
    expect((await products.getByBarcode('8694000000001'))!.currentStock, 8);
    expect((await products.getByBarcode('8694000000002'))!.currentStock, 4);

    // Raporda kalan tutar 300 TL (2 Defter = 240 TL + 1 Kalem = 60 TL)
    final report = await sales.getReport(
      from: DateTime(2026, 12, 25),
      to: DateTime(2026, 12, 26),
    );
    expect(report.saleCount, 1);
    expect(report.finalTotalKurus, 30000);
    expect(report.cashTotalKurus, 30000);
    final defterSummary = report.byProduct.firstWhere((p) => p.barcode == '8694000000001');
    expect(defterSummary.totalQuantity, 2);
    expect(defterSummary.totalRevenueKurus, 24000);

    // Sonra kalan tum satisi iptal edelim -> sadece kalan 2 Defter + 1 Kalem geri eklenmeli!
    final didCancel = await sales.cancelSale('sale-partial-1');
    expect(didCancel, isTrue);
    expect((await products.getByBarcode('8694000000001'))!.currentStock, 10);
    expect((await products.getByBarcode('8694000000002'))!.currentStock, 5);

    // Tekrar iptal etmeye calisirsak idempotent olmali
    expect(await sales.cancelSale('sale-partial-1'), isFalse);
    expect((await products.getByBarcode('8694000000001'))!.currentStock, 10);
  });
}
