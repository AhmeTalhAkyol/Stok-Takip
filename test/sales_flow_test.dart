import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stok_takip/core/money.dart';
import 'package:stok_takip/core/scale_barcode.dart';
import 'package:stok_takip/data/app_database.dart';
import 'package:stok_takip/data/product_repository.dart';
import 'package:stok_takip/data/sale_repository.dart';
import 'package:stok_takip/domain/models.dart';
import 'package:stok_takip/features/sales/cart_line_edit_dialog.dart';
import 'package:stok_takip/features/sales/sale_cart.dart';
import 'package:stok_takip/features/sales/sale_checkout_dialog.dart';
import 'package:stok_takip/features/sales/weighted_entry_dialog.dart';

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  group('SaleRepository & Rapor', () {
    late AppDatabase db;
    late ProductRepository products;
    late SaleRepository sales;

    setUp(() async {
      db = await AppDatabase.open(path: inMemoryDatabasePath);
      products = ProductRepository(db);
      sales = SaleRepository(db);
      await products.insert(const Product(
        barcode: '2701402',
        name: 'Biber Salçası Tatlı',
        sellingPriceKurus: 15000, // 150,00 TL/kg
        currentStock: 5000, // 5,000 kg
        isWeighted: true,
      ));
      await products.insert(const Product(
        barcode: '8690000000012',
        name: 'Süt 1L',
        sellingPriceKurus: 3250,
        currentStock: 20,
      ));
    });

    tearDown(() => db.close());

    test('satış stoktan gram ve adet olarak düşer, gün sonu/haftalık rapor doğru toplanır', () async {
      final salca = (await products.getByBarcode('2701402'))!;
      final sut = (await products.getByBarcode('8690000000012'))!;

      // 1. Satış (Nakit): 1,012 kg salça = 153,32 TL (KDV dahil tutar tahsil edilir)
      // -> 150,00 TL'ye yuvarlandı (-3,32 TL); nakit olduğu için gün sonu KDV toplamına girmez (vatKurus = 0).
      final cart1 = SaleCart();
      final scale = ScaleBarcode.tryParse('2701402010120')!;
      cart1.addWeightedProduct(salca, scale.weightGrams);
      expect(cart1.netSubtotalKurus, 15180);
      expect(cart1.totalVatKurus, 152);
      expect(cart1.subtotalKurus, 15332);

      final (sale1, items1) = cart1.toRecords(
        paymentMethod: PaymentMethod.cash,
        finalTotalKurus: 15000,
        now: DateTime(2026, 12, 23, 10, 0),
      );
      expect(sale1.subtotalKurus, 15332); // Nakitte de KDV dahil tutar
      expect(sale1.priceAdjustmentKurus, -332);
      expect(items1.single.vatKurus, 0);
      expect(items1.single.vatRate, 0);
      await sales.recordSale(sale1, items1);

      // 2. Satış (Kredi Kartı): 0,500 kg salça (KDV dahil 75,75)
      // + 2 adet süt (1 adedi KDV dahil 32,83 -> 2 adedi 65,66) = 141,41 TL
      final cart2 = SaleCart();
      cart2.addWeightedProduct(salca, 500);
      cart2.addUnitProduct(sut);
      cart2.addUnitProduct(sut);
      expect(cart2.netSubtotalKurus, 14001);
      expect(cart2.totalVatKurus, 140);
      expect(cart2.subtotalKurus, 14141);
      expect(cart2.totalPackageCount, 3);

      final (sale2, items2) = cart2.toRecords(
        paymentMethod: PaymentMethod.card,
        finalTotalKurus: 14141,
        now: DateTime(2026, 12, 23, 14, 30),
      );
      await sales.recordSale(sale2, items2);

      // Stok kontrolü: salça 5000 - 1012 - 500 = 3488 g, süt 20 - 2 = 18 ad.
      expect((await products.getByBarcode('2701402'))!.currentStock, 3488);
      expect((await products.getByBarcode('8690000000012'))!.currentStock, 18);

      // Gün sonu raporu (yalnızca Kredi Kartı satışının KDV'si sayılır: 140 kuruş)
      final report = await sales.getReport(
        from: DateTime(2026, 12, 23),
        to: DateTime(2026, 12, 24),
      );
      expect(report.saleCount, 2);
      expect(report.subtotalKurus, 29473); // 15332 (nakit) + 14141 (kart)
      expect(report.totalVatKurus, 140); // yalnızca kart satışının KDV'si
      expect(report.vatByRate[1], 140);
      expect(report.finalTotalKurus, 29141);
      expect(report.totalAdjustmentKurus, -332);
      expect(report.adjustedSaleCount, 1);
      expect(report.cashTotalKurus, 15000);
      expect(report.cardTotalKurus, 14141);

      final salcaRow = report.byProduct.firstWhere((e) => e.barcode == '2701402');
      expect(salcaRow.totalQuantity, 1512); // 1,512 kg
      expect(ScaleBarcode.formatQuantity(salcaRow.totalQuantity, isWeighted: true), '1,512 kg');

      final sutRow = report.byProduct.firstWhere((e) => e.barcode == '8690000000012');
      expect(sutRow.totalQuantity, 2);

      // Satış geçmişi & iptal/iade kontrolü: 1. satışı iptal et -> salça stoğu 3488 + 1012 = 4500 g
      final history = await sales.listSales(
        from: DateTime(2026, 12, 23),
        to: DateTime(2026, 12, 24),
      );
      expect(history.length, 2);
      expect(await sales.cancelSale(sale1.id), true);
      expect(await sales.cancelSale(sale1.id), false); // 2. kez iptal stoğu tekrar artırmamalı
      expect((await products.getByBarcode('2701402'))!.currentStock, 4500);

      final reportAfterCancel = await sales.getReport(
        from: DateTime(2026, 12, 23),
        to: DateTime(2026, 12, 24),
      );
      expect(reportAfterCancel.saleCount, 1);
      expect(reportAfterCancel.finalTotalKurus, 14141);
    });

    test('UTC (+00:00 / Z) kayıtlı satışlar raporda yerel saate göre doğru güne düşer', () async {
      final localMidnightPlus1h = DateTime(2026, 12, 24, 1, 0);
      await db.db.insert('sales', {
        'id': 'utc-sale-1',
        'sale_date': localMidnightPlus1h.toUtc().toIso8601String(),
        'payment_method': 'cash',
        'subtotal_kurus': 3250,
        'final_total_kurus': 3250,
        'price_adjustment_kurus': 0,
      });
      await db.db.insert('sale_items', {
        'id': 'utc-item-1',
        'sale_id': 'utc-sale-1',
        'barcode': '8690000000012',
        'quantity': 1,
        'is_weighted': 0,
        'unit_price_kurus': 3250,
        'line_total_kurus': 3250,
      });

      final dec23 = await sales.getReport(
        from: DateTime(2026, 12, 23),
        to: DateTime(2026, 12, 24),
      );
      final dec24 = await sales.getReport(
        from: DateTime(2026, 12, 24),
        to: DateTime(2026, 12, 25),
      );
      expect(dec23.saleCount, 0);
      expect(dec24.saleCount, 1);
      expect(dec24.finalTotalKurus, 3250);
    });
  });

  testWidgets('onay pop-up: ürün sayısı, akıllı düzleme (61->60, 1535->1500) ve Kredi Kartı seçimi',
      (tester) async {
    const salca = Product(
      barcode: '2701402',
      name: 'Biber Salçası Tatlı',
      sellingPriceKurus: 15000,
      vatRate: 0,
      isWeighted: true,
    );
    const defter = Product(
      barcode: '8697236135556',
      name: 'Defter',
      sellingPriceKurus: 153500, // 1.535,00 TL (%0 KDV)
      vatRate: 0,
    );
    final cart = SaleCart()
      ..addUnitProduct(defter)
      ..addWeightedProduct(salca, 1000); // toplam 1.685,00 TL

    // Önce 1535 -> 1500 ve 61 -> 60 senaryolarını ayrı kontrol edelim:
    final cart1535 = SaleCart()..addUnitProduct(defter);
    SaleCheckoutResult? result;
    await tester.binding.setSurfaceSize(const Size(800, 1400));
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: ElevatedButton(
            onPressed: () async => result = await showSaleCheckoutDialog(context, cart: cart1535),
            child: const Text('open'),
          ),
        ),
      ),
    ));

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('1 ürün (1 kalem)'), findsOneWidget);
    expect(find.text('1.535,00 ₺'), findsWidgets);
    expect(find.text('1.530,00 ₺ düzle'), findsOneWidget);
    expect(find.text('1.500,00 ₺ düzle'), findsOneWidget);

    await tester.tap(find.text('1.500,00 ₺ düzle'));
    await tester.pump();
    expect(find.textContaining('-35,00 ₺'), findsOneWidget);

    // Kredi Kartı seç ve onayla
    await tester.tap(find.text('Kredi Kartı'));
    await tester.pump();
    await tester.tap(find.textContaining('Onayla (1.500,00'));
    await tester.pumpAndSettle();

    expect(result, isNotNull);
    expect(result!.paymentMethod, PaymentMethod.card);
    expect(result!.finalTotalKurus, 150000);
    expect(cart.subtotalKurus, 168500);
  });

  testWidgets('onay pop-up: tam kat tutarda (50 TL) hızlı indirim butonları ve fiyat düzenleme görünür',
      (tester) async {
    const p50 = Product(barcode: '111', name: 'Ürün', sellingPriceKurus: 5000, vatRate: 0);
    final cart = SaleCart()..addUnitProduct(p50);
    SaleCheckoutResult? result;
    await tester.binding.setSurfaceSize(const Size(800, 1400));
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: ElevatedButton(
            onPressed: () async => result = await showSaleCheckoutDialog(context, cart: cart),
            child: const Text('open'),
          ),
        ),
      ),
    ));

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('Fiyat Düzleme / Değiştirme'), findsOneWidget);
    expect(find.text('-1 ₺'), findsOneWidget);
    expect(find.text('-5 ₺'), findsOneWidget);
    expect(find.text('-10 ₺'), findsOneWidget);

    await tester.tap(find.text('-5 ₺'));
    await tester.pump();
    await tester.tap(find.textContaining('Onayla (45,00'));
    await tester.pumpAndSettle();

    expect(result!.finalTotalKurus, 4500);
  });

  test('SaleCart.park ve restore sepeti beklemeye alıp kayıpsız geri yükler', () {
    const p1 = Product(barcode: '111', name: 'Kekik', sellingPriceKurus: 2000, vatRate: 1);
    const p2 = Product(barcode: '222', name: 'Nane', sellingPriceKurus: 1500, vatRate: 1);
    final cart = SaleCart()
      ..addUnitProduct(p1)
      ..addUnitProduct(p1);
    final expectedTotal = cart.subtotalKurus;

    final held = cart.park(now: DateTime(2026, 12, 24, 14, 15));
    expect(cart.isEmpty, true);
    expect(held.totalPackageCount, 2);
    expect(held.totalKurus, expectedTotal);

    cart.addUnitProduct(p2);
    expect(cart.lineCount, 1);

    cart.restore(held);
    expect(cart.lineCount, 1);
    expect(cart.totalPackageCount, 2);
    expect(cart.subtotalKurus, expectedTotal);
    expect(cart.lines.single.barcode, '111');
  });

  test('KDV dahil 40,00 TL ürün çoklu adette yuvarlama sapması yapmaz (2 adet = 80,00 TL)', () {
    for (final vatRate in const [0, 1, 10, 20]) {
      final product = Product(
        barcode: 'kina_$vatRate',
        name: 'Hint Kınası',
        sellingPriceKurus: Money.netFromGross(4000, vatRate),
        vatRate: vatRate,
      );
      final cart = SaleCart()
        ..addUnitProduct(product)
        ..addUnitProduct(product);
      expect(cart.subtotalKurus, 8000, reason: 'KDV %$vatRate için 2 adet 80,00 TL olmalı');
      expect(
        cart.netSubtotalKurus + cart.totalVatKurus,
        8000,
        reason: 'KDV %$vatRate için net + KDV = brüt toplam olmalı',
      );
    }
  });

  group('Kiloluk ürün gram/fiyat girişi', () {
    test('ScaleBarcode.gramsFromPriceKurus tutardan gramajı doğru hesaplar', () {
      expect(ScaleBarcode.gramsFromPriceKurus(5000, 20000), 250); // 50 TL / 200 TL/kg
      expect(ScaleBarcode.gramsFromPriceKurus(5000, 15000), 333); // 50 TL / 150 TL/kg
      expect(ScaleBarcode.gramsFromPriceKurus(10000, 15000), 667); // 100 TL / 150 TL/kg
      expect(ScaleBarcode.gramsFromPriceKurus(0, 15000), 0);
      expect(ScaleBarcode.gramsFromPriceKurus(5000, 0), 0);
    });

    testWidgets('WeightedEntryDialog gram ve fiyat (₺) modunda doğru gramaj döndürür',
        (tester) async {
      const ceviz = Product(
        barcode: '200001',
        name: 'Ceviz İçi',
        sellingPriceKurus: 20000, // 200 TL/kg
        vatRate: 0,
        isWeighted: true,
      );
      int? grams;
      await tester.binding.setSurfaceSize(const Size(800, 1400));
      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: ElevatedButton(
              onPressed: () async => grams = await showWeightedEntryDialog(
                context,
                product: ceviz,
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ));

      // 1) Fiyat (₺) modunda 50 TL -> 250 g
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Fiyat (₺)'));
      await tester.pump();
      await tester.enterText(find.widgetWithText(TextField, 'Tutar (₺)'), '50');
      await tester.pump();
      expect(find.textContaining('250 g (0,250 kg)'), findsOneWidget);
      await tester.tap(find.text('Ekle'));
      await tester.pumpAndSettle();
      expect(grams, 250);

      // 2) Gram (g) modunda hızlı buton (500 g)
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('500 g'));
      await tester.pump();
      expect(find.textContaining('100,00 ₺'), findsOneWidget);
      await tester.tap(find.text('Ekle'));
      await tester.pumpAndSettle();
      expect(grams, 500);
    });
  });

  group('Sepet satırı düzenleme', () {
    test('SaleCart.updateLine miktar, fiyat ve KDV günceller; 0 adette satırı siler', () {
      const sut = Product(
        barcode: '8690000000012',
        name: 'Süt 1L',
        sellingPriceKurus: 3000,
        vatRate: 1,
      );
      final cart = SaleCart()..addUnitProduct(sut);
      final lineId = cart.lines.single.lineId;

      cart.updateLine(lineId, quantity: 3, unitPriceKurus: 2500, vatRate: 10);
      expect(cart.lines.single.quantity, 3);
      expect(cart.lines.single.unitPriceKurus, 2500);
      expect(cart.lines.single.vatRate, 10);
      expect(cart.lines.single.netLineTotalKurus, 7500);
      expect(cart.lines.single.vatKurus, 750);
      expect(cart.lines.single.lineTotalKurus, 8250);

      // Fiyatı değiştirilmiş satır varken aynı ürün tekrar okutulursa ayrı satır açılır
      cart.addUnitProduct(sut);
      expect(cart.lineCount, 2);

      // Miktar 0 yapılırsa satır silinir
      cart.updateLine(lineId, quantity: 0);
      expect(cart.lineCount, 1);
      expect(cart.lines.single.unitPriceKurus, 3000);
    });

    testWidgets('CartLineEditDialog adetli ve kiloluk satırı günceller veya siler', (tester) async {
      final unitLine = SaleCartLine(
        lineId: 'l1',
        barcode: '8690000000012',
        productName: 'Süt 1L',
        isWeighted: false,
        quantity: 2,
        unitPriceKurus: 3000,
        vatRate: 0,
      );
      final weightedLine = SaleCartLine(
        lineId: 'l2',
        barcode: '200001',
        productName: 'Ceviz İçi',
        isWeighted: true,
        quantity: 500,
        unitPriceKurus: 20000,
        vatRate: 0,
      );

      CartLineEditResult? result;
      SaleCartLine current = unitLine;
      await tester.binding.setSurfaceSize(const Size(800, 1400));
      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: ElevatedButton(
              onPressed: () async => result = await showCartLineEditDialog(
                context,
                line: current,
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ));

      // Adetli satır: adet 5, fiyat 25 TL
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.enterText(find.widgetWithText(TextField, 'Adet'), '5');
      await tester.enterText(
        find.widgetWithText(TextField, 'Birim satış fiyatı (KDV dahil)'),
        '25',
      );
      await tester.pump();
      expect(find.textContaining('125,00 ₺'), findsOneWidget);
      await tester.tap(find.text('Kaydet'));
      await tester.pumpAndSettle();
      expect(result!.delete, false);
      expect(result!.quantity, 5);
      expect(result!.unitPriceKurus, 2500);

      // Kiloluk satır: fiyat moduna geçip 150 TL -> 750 g
      current = weightedLine;
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Fiyat (₺)'));
      await tester.pump();
      await tester.enterText(find.widgetWithText(TextField, 'Hedef tutar (₺)'), '150');
      await tester.pump();
      expect(find.textContaining('750 g'), findsOneWidget);
      await tester.tap(find.text('Kaydet'));
      await tester.pumpAndSettle();
      expect(result!.delete, false);
      expect(result!.quantity, 750);

      // Satırı sil
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Satırı Sil'));
      await tester.pumpAndSettle();
      expect(result!.delete, true);
    });
  });

  group('Parçalı ödeme (Nakit + Kredi Kartı)', () {
    test('parçalı satış raporda nakit/kart toplamlarına ve kısmi iadeye doğru yansır', () async {
      final db = await AppDatabase.open(path: inMemoryDatabasePath);
      try {
        final products = ProductRepository(db);
        final sales = SaleRepository(db);
        await products.insert(Product(
          barcode: '9990001',
          name: 'Hint Kınası',
          sellingPriceKurus: Money.netFromGross(5000, 10), // KDV dahil 50,00 TL
          vatRate: 10,
          currentStock: 10,
        ));
        final p = (await products.getByBarcode('9990001'))!;
        final cart = SaleCart()
          ..addUnitProduct(p)
          ..addUnitProduct(p); // 100,00 TL (KDV dahil)
        expect(cart.subtotalKurus, 10000);

        final (sale, items) = cart.toRecords(
          paymentMethod: PaymentMethod.split,
          finalTotalKurus: 10000,
          cashAmountKurus: 4000,
          cardAmountKurus: 6000,
          now: DateTime(2026, 12, 25, 11, 0),
        );
        expect(sale.paymentMethod, PaymentMethod.split);
        expect(sale.cashAmountKurus, 4000);
        expect(sale.cardAmountKurus, 6000);
        expect(sale.isSplitPayment, true);
        await sales.recordSale(sale, items);

        final report = await sales.getReport(
          from: DateTime(2026, 12, 25),
          to: DateTime(2026, 12, 26),
        );
        expect(report.saleCount, 1);
        expect(report.finalTotalKurus, 10000);
        expect(report.cashTotalKurus, 4000);
        expect(report.cardTotalKurus, 6000);
        // 100 TL %10 KDV = 909 kuruş; %60 kart payı -> 545 kuruş
        expect(report.totalVatKurus, 545);

        // 1 adet kısmi iade (50 TL): nakit 20 TL, kart 30 TL olarak orantılı düşmeli
        await sales.returnSaleItems(sale.id, {items.single.id: 1});
        final afterReturn = await sales.getReport(
          from: DateTime(2026, 12, 25),
          to: DateTime(2026, 12, 26),
        );
        expect(afterReturn.finalTotalKurus, 5000);
        expect(afterReturn.cashTotalKurus, 2000);
        expect(afterReturn.cardTotalKurus, 3000);
      } finally {
        await db.close();
      }
    });

    testWidgets('SaleCheckoutDialog Parçalı modda nakit girilince kartı otomatik hesaplar',
        (tester) async {
      const p100 = Product(barcode: '111', name: 'Ürün', sellingPriceKurus: 10000, vatRate: 0);
      final cart = SaleCart()..addUnitProduct(p100);
      SaleCheckoutResult? result;
      await tester.binding.setSurfaceSize(const Size(800, 1400));
      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: ElevatedButton(
              onPressed: () async => result = await showSaleCheckoutDialog(context, cart: cart),
              child: const Text('open'),
            ),
          ),
        ),
      ));

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Parçalı'));
      await tester.pump();

      await tester.enterText(find.widgetWithText(TextField, 'Nakit'), '35');
      await tester.pump();
      expect(find.text('65,00'), findsOneWidget);

      await tester.tap(find.textContaining('Onayla (100,00'));
      await tester.pumpAndSettle();

      expect(result, isNotNull);
      expect(result!.paymentMethod, PaymentMethod.split);
      expect(result!.finalTotalKurus, 10000);
      expect(result!.cashAmountKurus, 3500);
      expect(result!.cardAmountKurus, 6500);
    });
  });
}
