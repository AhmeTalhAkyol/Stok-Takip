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

  test('Indirimli satista kismi iade price_adjustment_kurus tutarliligini korur', () async {
    final sales = SaleRepository(appDb);
    await products.insert(const Product(
      barcode: '8695000000001',
      name: 'Büyük Ürün',
      sellingPriceKurus: 9600,
      currentStock: 5,
      vatRate: 0,
    ));
    await products.insert(const Product(
      barcode: '8695000000002',
      name: 'Küçük Ürün',
      sellingPriceKurus: 400,
      currentStock: 5,
      vatRate: 0,
    ));

    final saleDate = DateTime(2026, 12, 25, 15, 0);
    await sales.recordSale(
      Sale(
        id: 'sale-disc-1',
        saleDate: saleDate,
        paymentMethod: PaymentMethod.cash,
        subtotalKurus: 10000,
        finalTotalKurus: 9500, // 5 TL indirim
        priceAdjustmentKurus: -500,
      ),
      const [
        SaleItem(
          id: 'si-disc-1',
          saleId: 'sale-disc-1',
          barcode: '8695000000001',
          quantity: 1,
          isWeighted: false,
          unitPriceKurus: 9600,
          lineTotalKurus: 9600,
          vatRate: 0,
          vatKurus: 0,
        ),
        SaleItem(
          id: 'si-disc-2',
          saleId: 'sale-disc-1',
          barcode: '8695000000002',
          quantity: 1,
          isWeighted: false,
          unitPriceKurus: 400,
          lineTotalKurus: 400,
          vatRate: 0,
          vatKurus: 0,
        ),
      ],
    );

    // 96 TL'lik ürün iade edilir -> kalan subtotal 400, final_total 0'a kıstırılır,
    // price_adjustment_kurus = 0 - 400 = -400 olmalı (-500 değil!).
    final res = await sales.returnSaleItems('sale-disc-1', {'si-disc-1': 1});
    expect(res.fullyCancelled, isFalse);

    final list = await sales.listSales(
      from: DateTime(2026, 12, 25),
      to: DateTime(2026, 12, 26),
    );
    final updated = list.first.sale;
    expect(updated.subtotalKurus, 400);
    expect(updated.finalTotalKurus, 0);
    expect(updated.priceAdjustmentKurus, updated.finalTotalKurus - updated.subtotalKurus);
    expect(updated.priceAdjustmentKurus, -400);
  });

  test('Onayli fis satirinda updateEntry SKT (expiry_date) gunceller ve temizler', () async {
    await products.insert(const Product(
      barcode: '8696000000001',
      name: 'Krem',
      sellingPriceKurus: 10000,
    ));
    await receipts.confirmReceipt(
      Receipt(
        id: 'r-skt-edit',
        supplierName: 'Tedarikçi',
        receiptDate: DateTime(2026, 12, 25),
        totalAmountKurus: 20000,
      ),
      [
        StockEntry(
          id: 'e-skt-edit',
          receiptId: 'r-skt-edit',
          barcode: '8696000000001',
          quantity: 2,
          unitPurchasePriceKurus: 10000,
          expiryDate: DateTime(2027, 1, 15),
        ),
      ],
    );

    // SKT'yi yeni bir tarihe güncelle
    await receipts.updateEntry(StockEntry(
      id: 'e-skt-edit',
      receiptId: 'r-skt-edit',
      barcode: '8696000000001',
      quantity: 2,
      unitPurchasePriceKurus: 10000,
      expiryDate: DateTime(2027, 6, 30),
    ));
    var entries = await receipts.getEntries('r-skt-edit');
    expect(entries.single.entry.expiryDate, DateTime(2027, 6, 30));

    // SKT'yi kaldır (null)
    await receipts.updateEntry(const StockEntry(
      id: 'e-skt-edit',
      receiptId: 'r-skt-edit',
      barcode: '8696000000001',
      quantity: 2,
      unitPurchasePriceKurus: 10000,
      expiryDate: null,
    ));
    entries = await receipts.getEntries('r-skt-edit');
    expect(entries.single.entry.expiryDate, isNull);
  });

  test('Barkodsuz urun icin otomatik ic kod cakismadan sirali uretilir', () async {
    expect(await products.nextInternalBarcode(), '200001');

    await products.insert(const Product(
      barcode: '200001',
      name: 'Acik Ihlamur',
      sellingPriceKurus: 5000,
    ));
    expect(await products.nextInternalBarcode(), '200002');

    // Terazi barkodu (27...) ic kod sayacini etkilememeli
    await products.insert(const Product(
      barcode: '2701402',
      name: 'Biber Salcasi',
      sellingPriceKurus: 15000,
      isWeighted: true,
    ));
    // 13 haneli 20... barkodu ic kod sayacini etkilememeli
    await products.insert(const Product(
      barcode: '2012345678901',
      name: 'Uzun Barkodlu Urun',
      sellingPriceKurus: 9000,
    ));
    expect(await products.nextInternalBarcode(), '200002');
  });

  test('Fis/fatura silme (soft-delete) stoklari geri duser, listelerden cikarir ve idempotenttir',
      () async {
    await products.insert(const Product(
      barcode: '8697000000001',
      name: 'Silinecek Fis Urunu',
      sellingPriceKurus: 5000,
      currentStock: 2,
    ));

    final r = Receipt(
      id: 'rcpt-del-1',
      supplierName: 'Test Tedarikci',
      receiptDate: DateTime(2026, 12, 28, 9, 0),
      totalAmountKurus: 30000,
      docType: ReceiptType.invoice,
    );
    await receipts.confirmReceipt(r, [
      const StockEntry(
        id: 'ent-del-1',
        receiptId: 'rcpt-del-1',
        barcode: '8697000000001',
        quantity: 6,
        unitPurchasePriceKurus: 5000,
        vatRate: 20,
      ),
    ]);

    expect((await products.getByBarcode('8697000000001'))!.currentStock, 8);
    expect((await receipts.listReceipts()).length, 1);

    // Sil -> stok 8'den 2'ye geri dusmeli
    expect(await receipts.deleteReceipt('rcpt-del-1'), isTrue);
    expect((await products.getByBarcode('8697000000001'))!.currentStock, 2);
    expect(await receipts.listReceipts(), isEmpty);
    expect(await receipts.listSupplierSummaries(), isEmpty);
    expect(await products.lastPurchase('8697000000001'), isNull);
    expect(await products.purchaseHistory('8697000000001'), isEmpty);

    // Tekrar silmeye calisirsak idempotent olmali (stok tekrar dusmemeli)
    expect(await receipts.deleteReceipt('rcpt-del-1'), isFalse);
    expect((await products.getByBarcode('8697000000001'))!.currentStock, 2);
  });
}
