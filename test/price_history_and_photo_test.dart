import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stok_takip/core/receipt_photo_helper.dart';
import 'package:stok_takip/data/app_database.dart';
import 'package:stok_takip/data/product_repository.dart';
import 'package:stok_takip/data/receipt_repository.dart';
import 'package:stok_takip/domain/models.dart';
import 'package:stok_takip/features/price_history/price_history_screen.dart';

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
    await products.insert(const Product(
      barcode: '8680250144802',
      name: 'H.P ALOEVERA JEL 200 ML',
      sellingPriceKurus: 17000,
    ));
  });

  tearDown(() => db.close());

  test('geçmiş alış fiyatları sabit kalır ve kronolojik sıralanır; fotoğraf yolu saklanır', () async {
    await receipts.confirmReceipt(
      Receipt(
        id: 'r-1',
        supplierName: 'Tedarikçi A',
        receiptNo: 'F-01',
        receiptDate: DateTime(2026, 1, 10),
        totalAmountKurus: 85000,
        docType: ReceiptType.invoice,
        photoLocalPath: '/tmp/fatura1.jpg',
      ),
      [
        const StockEntry(
          id: 'e-1',
          receiptId: 'r-1',
          barcode: '8680250144802',
          quantity: 10,
          unitPurchasePriceKurus: 8500,
          vatRate: 20,
        ),
      ],
    );

    await receipts.confirmReceipt(
      Receipt(
        id: 'r-2',
        supplierName: 'Tedarikçi B',
        receiptNo: 'F-02',
        receiptDate: DateTime(2026, 3, 15),
        totalAmountKurus: 100000,
        docType: ReceiptType.receipt,
      ),
      [
        const StockEntry(
          id: 'e-2',
          receiptId: 'r-2',
          barcode: '8680250144802',
          quantity: 10,
          unitPurchasePriceKurus: 10000,
          vatRate: 0,
        ),
      ],
    );

    // Yeni alış eklendiğinde ilk alışın fiyatı (85,00 TL) sabit kalmalı
    final history = await products.purchaseHistory('8680250144802');
    expect(history.length, 2);
    expect(history[0].unitPriceKurus, 8500);
    expect(history[0].supplierName, 'Tedarikçi A');
    expect(history[1].unitPriceKurus, 10000);
    expect(history[1].supplierName, 'Tedarikçi B');

    // Ürün kartındaki güncel alış fiyatı da son fişe (100,00 TL KDV dahil -> %1 net) otomatik güncellenmeli
    final prodAfter = (await products.getByBarcode('8680250144802'))!;
    expect(prodAfter.purchasePriceKurus, 9901); // 10000 / 1.01 = 9901

    // Fotoğraf alanı saklanmış olmalı
    final summary = await receipts.getSummaryById('r-1');
    expect(summary!.receipt.photoLocalPath, '/tmp/fatura1.jpg');
    expect(summary.receipt.hasPhoto, true);
  });

  testWidgets('Ürün Fiyat Geçmişi ekranı arama, grafik ve eski fiyatları gösterir', (tester) async {
    await tester.runAsync(() async {
      await receipts.confirmReceipt(
        Receipt(
          id: 'r-1',
          supplierName: 'Tedarikçi A',
          receiptDate: DateTime(2026, 1, 10),
          totalAmountKurus: 85000,
        ),
        [
          const StockEntry(
            id: 'e-1',
            receiptId: 'r-1',
            barcode: '8680250144802',
            quantity: 10,
            unitPurchasePriceKurus: 8500,
          ),
        ],
      );
      await receipts.confirmReceipt(
        Receipt(
          id: 'r-2',
          supplierName: 'Tedarikçi B',
          receiptDate: DateTime(2026, 3, 15),
          totalAmountKurus: 102000,
        ),
        [
          const StockEntry(
            id: 'e-2',
            receiptId: 'r-2',
            barcode: '8680250144802',
            quantity: 10,
            unitPurchasePriceKurus: 10200,
          ),
        ],
      );
    });

    await tester.binding.setSurfaceSize(const Size(800, 1200));
    await tester.pumpWidget(
      Provider<ProductRepository>.value(
        value: products,
        child: const MaterialApp(home: PriceHistoryScreen()),
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();

    expect(find.text('H.P ALOEVERA JEL 200 ML'), findsOneWidget);
    await tester.tap(find.text('H.P ALOEVERA JEL 200 ML'));
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();

    expect(find.text('Alış Fiyatı Grafiği (KDV Dahil)'), findsOneWidget);
    expect(find.text('+20,0%'), findsOneWidget); // 85 -> 102 = +%20
    expect(find.text('+17,00 ₺'), findsOneWidget);
    expect(find.textContaining('Tedarikçi A'), findsOneWidget);
    expect(find.textContaining('Tedarikçi B'), findsOneWidget);
  });

  test('detectImageFormat PNG, WebP ve JPEG başlıklarını doğru ayırt eder', () {
    final png = detectImageFormat(Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]));
    expect(png.extension, 'png');
    expect(png.mimeType, 'image/png');

    final webp = detectImageFormat(Uint8List.fromList([
      0x52, 0x49, 0x46, 0x46, 0x00, 0x00, 0x00, 0x00, 0x57, 0x45, 0x42, 0x50,
    ]));
    expect(webp.extension, 'webp');
    expect(webp.mimeType, 'image/webp');

    final jpg = detectImageFormat(Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0]));
    expect(jpg.extension, 'jpg');
    expect(jpg.mimeType, 'image/jpeg');
  });
}
