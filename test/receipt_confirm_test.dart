import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stok_takip/data/app_database.dart';
import 'package:stok_takip/data/draft_store.dart';
import 'package:stok_takip/data/product_repository.dart';
import 'package:stok_takip/data/receipt_repository.dart';
import 'package:stok_takip/domain/models.dart';
import 'package:stok_takip/features/receipt/receipt_confirm_sheet.dart';
import 'package:stok_takip/features/receipt/receipt_draft.dart';

ReceiptDraft _draft() => ReceiptDraft(supplierName: 'Tedarikçi A', receiptDate: DateTime(2026, 12, 23), receiptNo: 'F-1')
  ..putLine(DraftLine(barcode: '0001', productName: 'Süt', quantity: 12, unitPriceKurus: 2500))
  ..putLine(DraftLine(barcode: '0002', productName: 'Şeker', quantity: 6, unitPriceKurus: 4000));

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  group('kayıt', () {
    late AppDatabase db;
    setUp(() async {
      db = await AppDatabase.open(path: inMemoryDatabasePath);
      final products = ProductRepository(db);
      await products.insert(const Product(barcode: '0001', name: 'Süt', currentStock: 3));
      await products.insert(const Product(barcode: '0002', name: 'Şeker'));
    });
    tearDown(() => db.close());

    test('taslak saklanır ve geri yüklenir', () async {
      final store = DraftStore(db);
      final d = _draft();
      await store.save(d);
      final loaded = (await store.load())!;
      expect(loaded.id, d.id);
      expect(loaded.receiptNo, 'F-1');
      expect(loaded.lines.length, 2);
      expect(loaded.totalKurus, d.totalKurus);
      await store.clear();
      expect(await store.load(), isNull);
    });

    test('taslak -> tek transaction ile kayıt', () async {
      final d = _draft();
      final (receipt, entries) = d.toRecords(totalAmountKurus: 54000);
      await ReceiptRepository(db).confirmReceipt(receipt, entries);
      final products = ProductRepository(db);
      expect((await products.getByBarcode('0001'))!.currentStock, 15);
      expect((await products.getByBarcode('0002'))!.currentStock, 6);
      final r = await db.db.query('receipts');
      expect(r.single['id'], d.id);
      expect(r.single['total_amount_kurus'], 54000);
      final e = await db.db.query('stock_entries');
      expect(e.length, 2);
      expect(e.map((x) => (x['id'] as String).length).toSet(), {36});
      // aynı fiş iki kez kaydedilemez (PK) ve stok değişmez
      await expectLater(ReceiptRepository(db).confirmReceipt(receipt, entries), throwsA(anything));
      expect((await products.getByBarcode('0001'))!.currentStock, 15);
    });
  });

  group('onay paneli', () {
    Future<int?> run(WidgetTester tester, Future<void> Function() interact) async {
      int? result;
      await tester.binding.setSurfaceSize(const Size(800, 1400));
      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: ElevatedButton(
              onPressed: () async => result = await showReceiptConfirmSheet(context, _draft()),
              child: const Text('open'),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await interact();
      await tester.pumpAndSettle();
      return result;
    }

    FilledButton saveButton(WidgetTester t) =>
        t.widget<FilledButton>(find.ancestor(of: find.text('Onayla ve kaydet'), matching: find.byType(FilledButton)));

    testWidgets('eşleşen toplam doğrudan kaydedilir', (tester) async {
      final r = await run(tester, () async {
        expect(saveButton(tester).onPressed, isNull);
        await tester.enterText(find.byType(TextField), '540,00');
        await tester.pump();
        expect(find.text('Toplamlar eşleşiyor.'), findsOneWidget);
        await tester.tap(find.text('Onayla ve kaydet'));
      });
      expect(r, 54000);
    });

    testWidgets('fark varsa onay kutusu gerekir', (tester) async {
      final r = await run(tester, () async {
        await tester.enterText(find.byType(TextField), '541');
        await tester.pump();
        expect(find.textContaining('Fark: +1,00'), findsOneWidget);
        expect(saveButton(tester).onPressed, isNull);
        await tester.tap(find.byType(Checkbox));
        await tester.pump();
        await tester.tap(find.text('Onayla ve kaydet'));
      });
      expect(r, 54100);
    });
  });
}
