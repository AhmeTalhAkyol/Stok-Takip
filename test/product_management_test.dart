import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stok_takip/data/app_database.dart';
import 'package:stok_takip/data/product_repository.dart';
import 'package:stok_takip/domain/models.dart';
import 'package:stok_takip/features/product_search/product_edit_sheet.dart';

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  group('ProductRepository.listAll', () {
    late AppDatabase db;
    late ProductRepository repo;

    setUp(() async {
      db = await AppDatabase.open(path: inMemoryDatabasePath);
      repo = ProductRepository(db);
      await repo.insert(const Product(barcode: '0001', name: 'Süt 1L', sellingPriceKurus: 3000));
      await repo.insert(const Product(barcode: '0002', name: 'Şeker 1 kg', isActive: false));
    });
    tearDown(() => db.close());

    test('pasif ürünler varsayılan olarak gizlenir, istenirse gelir', () async {
      final activeOnly = await repo.listAll();
      expect(activeOnly.map((e) => e.product.barcode), ['0001']);

      final all = await repo.listAll(includeInactive: true);
      expect(all.map((e) => e.product.barcode), ['0001', '0002']);
    });

    test('Türkçe ı/i/İ/I, birleşik işaretler ve çok kelimeli arama sorunsuz eşleşir', () async {
      await repo.insert(const Product(
        barcode: '8680250143935',
        name: 'H.P ANDIZ PEKMEZİ 300 GR',
      ));
      for (final q in ['andız', 'andiz', 'ANDIZ', 'ANDİZ', 'ANDI\u0307Z', 'andiz 300', 'pekmezı andiz']) {
        final res = await repo.listAll(query: q);
        expect(
          res.map((e) => e.product.barcode),
          contains('8680250143935'),
          reason: 'Sorgu eşleşmeli: "$q"',
        );
      }
    });

    test('güncelleme ad, fiyat, koli ve aktifliği değiştirir ama stoğa dokunmaz', () async {
      await db.db.rawUpdate('UPDATE products SET current_stock = 15 WHERE barcode = ?', ['0001']);
      await repo.update(const Product(
        barcode: '0001',
        name: 'Tam Yağlı Süt',
        sellingPriceKurus: 3550,
        currentStock: 0, // yok sayılmalı
        packSize: 12,
        isActive: false,
      ));
      final p = (await repo.getByBarcode('0001'))!;
      expect(p.name, 'Tam Yağlı Süt');
      expect(p.sellingPriceKurus, 3550);
      expect(p.packSize, 12);
      expect(p.isActive, false);
      expect(p.currentStock, 15);
    });

    test('adjustStock sebepsiz veya sebepli stoğu düzeltir ve geçmişe yazar', () async {
      await db.db.rawUpdate('UPDATE products SET current_stock = 12 WHERE barcode = ?', ['0001']);
      final d1 = await repo.adjustStock(barcode: '0001', newStock: 10); // sebep boş
      expect(d1, -2);
      final d2 = await repo.adjustStock(barcode: '0001', newStock: 15, reason: 'Sayım');
      expect(d2, 5);
      expect((await repo.getByBarcode('0001'))!.currentStock, 15);

      final history = await repo.listStockAdjustments(barcode: '0001');
      expect(history.length, 2);
      expect(history[0].delta, 5);
      expect(history[0].reason, 'Sayım');
      expect(history[1].delta, -2);
      expect(history[1].reason, '');
    });

    test('barkod düzenleme stok ve bağlı fiş/satış/düzeltme kayıtlarını güvenle taşır', () async {
      await db.db.rawUpdate('UPDATE products SET current_stock = 12 WHERE barcode = ?', ['0001']);
      await db.db.insert('receipts', {
        'id': 'r1',
        'supplier_name': 'Tedarikçi',
        'receipt_date': DateTime(2026, 12, 20).toIso8601String(),
        'total_amount_kurus': 10000,
      });
      await db.db.insert('stock_entries', {
        'id': 'se1',
        'receipt_id': 'r1',
        'barcode': '0001',
        'quantity': 10,
        'unit_purchase_price_kurus': 1000,
      });
      await db.db.insert('sales', {
        'id': 's1',
        'sale_date': DateTime(2026, 12, 21).toIso8601String(),
        'payment_method': 'cash',
        'subtotal_kurus': 3000,
        'final_total_kurus': 3000,
        'price_adjustment_kurus': 0,
      });
      await db.db.insert('sale_items', {
        'id': 'si1',
        'sale_id': 's1',
        'barcode': '0001',
        'quantity': 1,
        'is_weighted': 0,
        'unit_price_kurus': 3000,
        'line_total_kurus': 3000,
      });
      await repo.adjustStock(barcode: '0001', newStock: 15, reason: 'Sayım');

      await repo.update(
        const Product(
          barcode: '8690000009999',
          name: 'Süt 1L Yeni',
          sellingPriceKurus: 3200,
        ),
        oldBarcode: '0001',
      );

      final oldProd = (await repo.getByBarcode('0001'))!;
      expect(oldProd.isActive, isFalse);
      expect(oldProd.currentStock, 0);
      final moved = (await repo.getByBarcode('8690000009999'))!;
      expect(moved.name, 'Süt 1L Yeni');
      expect(moved.currentStock, 15);
      expect(moved.sellingPriceKurus, 3200);

      final entries = await db.db.query('stock_entries', where: 'id = ?', whereArgs: ['se1']);
      expect(entries.single['barcode'], '8690000009999');
      final saleItems = await db.db.query('sale_items', where: 'id = ?', whereArgs: ['si1']);
      expect(saleItems.single['barcode'], '8690000009999');
      final adjustments = await repo.listStockAdjustments(barcode: '8690000009999');
      expect(adjustments.length, 1);

      // Mevcut başka bir ürünün barkoduna değiştirmeye çalışınca hata fırlatmalı
      await expectLater(
        () => repo.update(
          const Product(barcode: '0002', name: 'Çakışan'),
          oldBarcode: '8690000009999',
        ),
        throwsStateError,
      );
      expect(await repo.getByBarcode('8690000009999'), isNotNull);
    });
  });

  group('ProductEditSheet', () {
    Future<Product?> open(
      WidgetTester tester, {
      Product? product,
      required Future<void> Function() interact,
    }) async {
      Product? result;
      await tester.binding.setSurfaceSize(const Size(800, 1400));
      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: ElevatedButton(
              onPressed: () async => result = await showProductEditSheet(context, product: product),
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

    testWidgets('yeni ürün baştaki sıfırlarla, alış fiyatı ve KDV oranıyla oluşturulur', (tester) async {
      final p = await open(tester, interact: () async {
        expect(find.text('Satış KDV hariç'), findsNothing);
        await tester.enterText(find.widgetWithText(TextFormField, 'Barkod *'), '0098765');
        await tester.enterText(find.widgetWithText(TextFormField, 'Ürün adı *'), 'Çay 500g');
        await tester.enterText(find.widgetWithText(TextFormField, 'Alış fiyatı (KDV hariç)'), '100');
        await tester.enterText(find.widgetWithText(TextFormField, 'Satış fiyatı (KDV dahil)'), '150,60');
        await tester.enterText(find.widgetWithText(TextFormField, 'Koli içi (ops.)'), '12');
        await tester.tap(find.text('%20'));
        await tester.pump();
        expect(find.textContaining('Alış KDV dahil (+%20): 120,00 ₺'), findsOneWidget);
        expect(find.textContaining('Satış KDV hariç: 125,50 ₺'), findsOneWidget);
        await tester.tap(find.text('Ürünü kaydet'));
      });
      expect(p!.barcode, '0098765');
      expect(p.name, 'Çay 500g');
      expect(p.purchasePriceKurus, 10000);
      expect(p.sellingPriceKurus, 12550);
      expect(p.sellingPriceWithVatKurus, 15060);
      expect(p.vatRate, 20);
      expect(p.packSize, 12);
      expect(p.isActive, true);
    });

    testWidgets('mevcut ürün düzenlenir ve pasife alınır', (tester) async {
      const existing = Product(
        barcode: '0001',
        name: 'Süt 1L',
        sellingPriceKurus: 3000,
        vatRate: 0,
        currentStock: 8,
      );
      final p = await open(tester, product: existing, interact: () async {
        expect(find.text('Barkod: 0001  •  Mevcut stok: 8 ad.'), findsOneWidget);
        await tester.enterText(find.widgetWithText(TextFormField, 'Satış fiyatı (KDV dahil)'), '34,90');
        await tester.tap(find.text('Aktif ürün'));
        await tester.pump();
        await tester.tap(find.text('Değişiklikleri kaydet'));
      });
      expect(p!.barcode, '0001');
      expect(p.sellingPriceKurus, 3490);
      expect(p.currentStock, 8);
      expect(p.isActive, false);
    });

    testWidgets('KDV dahil satış fiyatı (300 TL, %1 KDV) KDV hariç olarak otomatik hesaplanır',
        (tester) async {
      const existing = Product(
        barcode: '0001',
        name: 'Süt 1L',
        sellingPriceKurus: 0,
        vatRate: 1,
      );
      final p = await open(tester, product: existing, interact: () async {
        await tester.enterText(
          find.widgetWithText(TextFormField, 'Satış fiyatı (KDV dahil)'),
          '300',
        );
        await tester.pump();
        expect(find.textContaining('Satış KDV hariç: 297,03 ₺'), findsOneWidget);
        await tester.tap(find.text('Değişiklikleri kaydet'));
      });
      expect(p!.sellingPriceKurus, 29703);
      expect(p.sellingPriceWithVatKurus, 30000);
    });

    testWidgets('mevcut ürünün barkodu düzenlenebilir ve baştaki sıfırlar korunur', (tester) async {
      const existing = Product(
        barcode: '200001',
        name: 'Süt 1L',
        sellingPriceKurus: 3000,
        currentStock: 8,
      );
      final p = await open(tester, product: existing, interact: () async {
        await tester.enterText(find.widgetWithText(TextFormField, 'Barkod *'), '008691234');
        await tester.pump();
        await tester.tap(find.text('Değişiklikleri kaydet'));
      });
      expect(p!.barcode, '008691234');
      expect(p.name, 'Süt 1L');
      expect(p.currentStock, 8);
    });

    testWidgets('değişiklik yapıldıysa geri/vazgeç çıkışında onay penceresi çıkar', (tester) async {
      await tester.binding.setSurfaceSize(const Size(800, 1400));
      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: ElevatedButton(
              onPressed: () => showProductEditSheet(context),
              child: const Text('open'),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      // Ürün adı gir -> değişiklik oldu
      await tester.enterText(find.widgetWithText(TextFormField, 'Ürün adı *'), 'Yeni Bitki Çayı');
      await tester.pump();

      // Vazgeç'e bas -> uyarı pop-up'ı çıkmalı
      await tester.tap(find.text('Vazgeç'));
      await tester.pumpAndSettle();
      expect(find.text('Değişiklikler kaydedilmedi'), findsOneWidget);

      // Devam Et'e bas -> form kapanmamalı
      await tester.tap(find.text('Devam Et'));
      await tester.pumpAndSettle();
      expect(find.text('Yeni Ürün'), findsOneWidget);

      // Tekrar Vazgeç -> Kaydetmeden Çık -> form kapanmalı
      await tester.tap(find.text('Vazgeç'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Kaydetmeden Çık'));
      await tester.pumpAndSettle();
      expect(find.text('Yeni Ürün'), findsNothing);
    });
  });
}
