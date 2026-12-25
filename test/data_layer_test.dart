import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stok_takip/core/money.dart';
import 'package:stok_takip/data/app_database.dart';
import 'package:stok_takip/data/product_repository.dart';
import 'package:stok_takip/data/receipt_repository.dart';
import 'package:stok_takip/domain/models.dart';

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  group('Money', () {
    test('parse', () {
      expect(Money.parseToKurus('12,50'), 1250);
      expect(Money.parseToKurus('12.5'), 1250);
      expect(Money.parseToKurus('1.250,75'), 125075);
      expect(Money.parseToKurus('1250'), 125000);
      expect(Money.parseToKurus('1.250'), 125000);
      expect(Money.parseToKurus('0,05'), 5);
      expect(Money.parseToKurus('abc'), isNull);
      expect(Money.parseToKurus('1,234'), 123400); // binlik gibi okunur
      expect(Money.parseToKurus('1,2,3'), isNull);
    });
    test('format & hesap', () {
      expect(Money.format(125050), '1.250,50');
      expect(Money.format(5), '0,05');
      expect(Money.unitFromTotal(1000, 3), 333);
      expect(Money.unitFromTotal(1001, 2), 501);
      expect(Money.lineTotal(12, 1999), 23988);
      expect(Money.profitPercent(10000, 15000), 50.0);
      expect(Money.formatProfitPercent(50.0), '+%50,0');
      expect(Money.profitPercent(10000, 9000), -10.0);
      expect(Money.formatProfitPercent(-10.0), '-%10,0');
      expect(Money.profitPercent(0, 15000), isNull);
    });
  });

  group('DB', () {
    late AppDatabase db;
    late ProductRepository products;
    late ReceiptRepository receipts;

    setUp(() async {
      db = await AppDatabase.open(path: inMemoryDatabasePath);
      products = ProductRepository(db);
      receipts = ReceiptRepository(db);
      await products.insert(const Product(barcode: '0012345', name: 'Süt 1L', sellingPriceKurus: 3000));
    });
    tearDown(() => db.close());

    test('baştaki sıfırlar korunur', () async {
      expect((await products.getByBarcode('0012345'))?.barcode, '0012345');
    });

    test('fiş onayı stok ve son alışı günceller', () async {
      await receipts.confirmReceipt(
        Receipt(id: 'r1', supplierName: 'A', receiptDate: DateTime(2026, 1, 1), totalAmountKurus: 24000),
        [StockEntry(id: 'e1', receiptId: 'r1', barcode: '0012345', quantity: 12, unitPurchasePriceKurus: 2000)],
      );
      await receipts.confirmReceipt(
        Receipt(id: 'r2', supplierName: 'A', receiptDate: DateTime(2026, 2, 1), totalAmountKurus: 12600),
        [StockEntry(id: 'e2', receiptId: 'r2', barcode: '0012345', quantity: 6, unitPurchasePriceKurus: 2100)],
      );
      expect((await products.getByBarcode('0012345'))!.currentStock, 18);
      final last = await products.lastPurchase('0012345');
      expect(last!.quantity, 6);
      expect(last.unitPriceKurus, 2100);
      expect(last.date, DateTime(2026, 2, 1));
    });

    test('hata olursa transaction geri alınır', () async {
      await expectLater(
        receipts.confirmReceipt(
          Receipt(id: 'r3', supplierName: 'B', receiptDate: DateTime(2026, 3, 1), totalAmountKurus: 1),
          [
            StockEntry(id: 'e3', receiptId: 'r3', barcode: '0012345', quantity: 5, unitPurchasePriceKurus: 1),
            StockEntry(id: 'e4', receiptId: 'r3', barcode: 'YOK', quantity: 1, unitPurchasePriceKurus: 1),
          ],
        ),
        throwsA(anything),
      );
      expect((await products.getByBarcode('0012345'))!.currentStock, 0);
      expect(await db.db.query('receipts'), isEmpty);
      expect(await db.db.query('stock_entries'), isEmpty);
    });

    test('arama ad ve barkodla çalışır', () async {
      expect((await products.search('süt')).length, 1);
      expect((await products.search('0012')).length, 1);
      expect(await products.search('xyz'), isEmpty);
      await products.insert(const Product(barcode: '2', name: 'ŞEKER 1 kg'));
      expect((await products.search('seker')).length, 1);
      expect((await products.search('şeker')).length, 1);
    });
  });
}
